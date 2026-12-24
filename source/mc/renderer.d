module mc.renderer;

// Vulkan renderer with two back ends that draw the same triangle meshes:
//  - rasterizer: sun / moon shadow map, then a render pass with depth buffer: opaque blocks, then water.
//    Lit with that, the sky and block light of light.d and baked ambient occlusion
//  - path tracer: the first hits are rasterized, compute shaders with ray queries (a bottom level acceleration structure
//    per mesh, the top level one is built for every frame) collect the light and filter it, see shaders/common.glsl
// Both render at settings.scale * window size and finish with temporal anti aliasing / upscaling (shaders/taa.comp).
// The heads up display (hud.d) is drawn on top at window resolution (shaders/hud.vert, hud.frag).
//
// While the gpu works on one frame the next one is already recorded. What the processor writes exists twice for that, see
// FrameSlot. The gpu itself does one frame after the other.
//
// After initialize() everything runs in the render thread, which also has the loop that calls it (render_thread.d).

import vulkan;
import vulkan_core;
import vulkan_tools;
import glfw3;
import functions;
import utils;
import mc.mesh;
import mc.vmath;
import mc.hud : HudVertex;
import mc.perf;
import mc.render_thread : Frame, MeshHandle, RenderSettings, Reference, PathFeature, MovingRange, Model;
import mc.list;
import mc.lights;
import mc.gpu_data;
import mc.debug_view;
import mc.world : chunkSize;
import mc.capture;
import mc.textures;
import mc.texture_images;
import png;
import core.stdc.string : memcpy, memset, strlen;

enum uint maxInstances = 4096; // enough for the largest render distance
enum uint maxPlayerVertices = 64 * 1024; // the models of players and entities, rebuilt every frame
enum uint maxHeldVertices = 4 * 1024; // what the player holds in the hand
enum float nearPlane = 0.05f;
enum float farPlane = 400.0f;
enum uint maxHudVertices = 393216; // the inventory of the survival mode is full of icons
enum uint shadowMapSize = 2048;
enum float shadowRadius = 64.0f; // blocks around the camera that have shadows

// a triangle mesh on the gpu
struct GpuMesh {
	AllocatedResource!Buffer vertexBuffer;
	uint vertexCount; // vertices in use
	uint capacity; // vertices that fit into the buffer
	uint listIndex;
	bool dynamic; // has other vertices in every frame
	bool blasReady;
	// ray tracing
	AllocatedResource!Buffer blasBuffer;
	AccelerationStructure blas;
	AllocatedResource!Buffer scratch;
	VkAccelerationStructureGeometryKHR geometry;
	VkAccelerationStructureBuildRangeInfoKHR rangeInfo;
	VkAccelerationStructureBuildSizesInfoKHR sizeInfo;
	VkDeviceAddress blasAddress;
	// what glows in it
	Light* lamps;
	uint lampCount;
	@disable this(ref return scope GpuMesh rhs);
}

struct TargetImage {
	AllocatedResource!Image image;
	ImageView view;
	bool needsInit;
}

enum uint framesInFlight = 2;

// what belongs to one of the frames that are on their way
struct FrameSlot {
	CommandBuffer scene, output; // the second one has to wait for the image of the window
	Fence fence;
	Semaphore imageReady;
	bool busy; // the gpu has not finished it yet
	QueryPool queries;
	bool[GpuPass.count] measured;
	AllocatedResource!Buffer frameBuffer, shadowParams, hudVertices, instances, lightUpload, tlasInstances, meshTable;
	GpuMesh* creatures; // players, entities, particles
	GpuMesh* held; // what the player holds in the hand
	AllocatedResource!Buffer creaturesBefore, heldBefore; // their vertices in the last frame
	DescriptorSet rasterSet, taaSet, gbufferSet, traceSet;
	List!(GpuMesh*) built; // their scratch memory is not needed any more when the frame is finished
	List!(GpuMesh*) garbage; // earlier frames may still show them
	AllocatedResource!Buffer capture;
	char[200] captureFile = 0;
	uint captureWidth, captureHeight;
	@disable this(ref return scope FrameSlot rhs);
}

// one of the images of a set of textures, see textures.d
struct TextureArray {
	AllocatedResource!Image image;
	ImageView view;
}

struct Renderer {
	bool rtSupported; // the device can ray trace
	RenderSettings settings; // of the current frame
	bool needsResize; // the swapchain does not fit anymore
	bool initialized;
	private bool haveImage; // that can be drawn into
	private uint imageIndex;
	private int requestedWidth, requestedHeight; // size of the window in the last frame
	private bool discardHistory;
	private uint draws, triangles; // of the current frame
	VkExtent2D extent; // window
	VkExtent2D renderExtent; // scene resolution

	Instance instance;
	Device device;
	CommandPool cmdPool;
	CommandBuffer setupCommands;
	private CommandBuffer* cmdBuffer; // the one that is being recorded
	MemoryAllocator memoryAllocator;
	Queue* queue;
	Fence setupFence;

	// the times of the passes
	private bool canMeasure;
	private ulong timestampMask;
	private FramePerf perf;
	private double meshBytes = 0;
	private uint meshCount;
	VkMemoryAllocateFlagsInfo flagsInfo;

	Surface surface;
	Swapchain swapchain;
	VkSurfaceCapabilitiesKHR capabilities;
	Vector!ImageView swapchainViews;
	Vector!Semaphore renderDone; // one per image of the window
	Framebuffer sceneFramebuffer;
	AllocatedResource!Image depthImage;
	ImageView depthView;

	// rasterizer
	Shader vertShader;
	Shader fragShader;
	RenderPass renderPass;
	PipelineLayout rasterLayout;
	GraphicsPipeline rasterPipeline;

	// path tracer
	Shader[TracePass.count] traceShaders;
	ComputePipeline[TracePass.count] tracePipelines;
	DescriptorSetLayout traceSetLayout;
	DescriptorPool tracePool;
	PipelineLayout traceLayout;
	Shader gbufferVertShader, gbufferFragShader, gbufferWaterShader;
	RenderPass gbufferPass;
	DescriptorSetLayout gbufferSetLayout;
	DescriptorPool gbufferPool;
	PipelineLayout gbufferLayout;
	GraphicsPipeline gbufferPipeline, gbufferWaterPipeline;
	Framebuffer[2] gbufferFramebuffers;
	AllocatedResource!Buffer lightBuffer, cellBuffer, cacheBuffer, noiseBuffer;
	AllocatedResource!Buffer[2] reservoirs;
	private uint reservoirCount, referenceWidth;
	private LightGrid grid;
	private uint[8] changes; // chunks
	private uint changeCount;
	private bool everythingChanged = true;
	private bool meshesChanged; // any chunk, also those that are not in the list
	private Vec3 lastSun, fadeSun; // in the last frame, and when the radiance cache was faded for the last time
	private Reference reference;
	private uint referenceSamples; // in the picture
	private bool referenceSaved;
	TargetImage[Target.count] targets;
	Shader taaShader;
	ComputePipeline taaPipeline;
	DescriptorSetLayout taaSetLayout;
	DescriptorPool taaPool;
	PipelineLayout taaLayout;
	Sampler historySampler;
	Vector!(GpuMesh*) pending; // meshes whose acceleration structure is built in the next frame
	size_t pendingCount;
	Camera prevCamera;
	bool havePrevCamera;
	private Mat4 lastViewProj;
	private float[2] lastJitter = 0;
	// what moved in the last frame, to know how
	private List!Vertex lastCreatures, lastHeld, vertexWork;
	private List!MovingRange lastRanges;
	private List!Model lastModels;
	private List!InstanceData instances;
	uint frameNumber;
	Tlas tlas;

	TextureArray[2][textureSets] textures; // colors and normals of every set, loaded when they are needed
	private bool[textureSets] texturesLoaded;
	Sampler textureSampler;

	Vector!(GpuMesh*) meshes; // all meshes, null = free slot
	private Vector!(GpuMesh*) byHandle; // the meshes of the game thread

	// lighting of the rasterizer (declared after the resources it uses, so that it is destroyed first)
	Shader waterShader;
	Shader waterAbsorbShader;
	Shader shadowShader;
	RenderPass shadowRenderPass;
	AllocatedResource!Image shadowImage;
	ImageView shadowView;
	Framebuffer shadowFramebuffer;
	Sampler shadowSampler;
	DescriptorSetLayout rasterSetLayout;
	DescriptorPool rasterPool;
	PipelineLayout shadowLayout;
	GraphicsPipeline shadowPipeline;
	GraphicsPipeline waterAbsorbPipeline;
	GraphicsPipeline waterPipeline;
	Shader skyVertShader;
	Shader skyFragShader;
	PipelineLayout skyLayout;
	GraphicsPipeline skyPipeline;

	// heads up display (declared after the resources it uses, so that it is destroyed first)
	Shader hudVertShader;
	Shader hudFragShader;
	RenderPass hudRenderPass;
	DescriptorSetLayout hudSetLayout;
	DescriptorPool hudPool;
	DescriptorSet hudSet;
	PipelineLayout hudLayout;
	GraphicsPipeline hudPipeline;
	Vector!Framebuffer hudFramebuffers; // one per swapchain image
	AllocatedResource!Image fontImage;
	ImageView fontView;
	uint hudVertexCount;

	FrameSlot[framesInFlight] slots;
	private FrameSlot* slot; // the current one

	@disable this(ref return scope Renderer rhs);

	~this() {
		if (!initialized) return;
		vkDeviceWaitIdle(device.device);
		finishAll();
		foreach (i; 0 .. meshes.length) {
			if (meshes[i] !is null) freeMesh(meshes[i]);
		}
	}

	// ---- setup ----

	bool initialize(Window)(ref Window window) {
		version (OSX) {
			enum uint apiVersion = VK_API_VERSION_1_0;
		} else {
			enum uint apiVersion = VK_API_VERSION_1_3;
		}
		bool validation = envFlagSet("MC_VALIDATION");
		const(char)*[1] layerStorage;
		layerStorage[0] = "VK_LAYER_KHRONOS_validation";
		const(char)*[] layers = layerStorage[0 .. validation ? 1 : 0];
		auto windowExtensions = window.getRequiredExtensions();
		instance = Instance("minecraft", 1, apiVersion, layers, windowExtensions);
		if (instance.physicalDevices.length == 0) {
			writeln("no vulkan device found");
			return false;
		}
		rtSupported = !envFlagSet("MC_NO_RT") && instance.physicalDevices[0].hasExtensions(array("VK_KHR_swapchain", "VK_KHR_acceleration_structure", "VK_KHR_ray_query", "VK_KHR_spirv_1_4", "VK_KHR_deferred_host_operations", "VK_KHR_shader_float_controls"));

		VkPhysicalDeviceFeatures features;
		features.shaderStorageImageWriteWithoutFormat = VK_TRUE;
		features.shaderStorageImageReadWithoutFormat = VK_TRUE;
		features.independentBlend = VK_TRUE; // water blends the color but not the depth output
		if (rtSupported) features.shaderStorageImageExtendedFormats = VK_TRUE;
		bool anisotropy = instance.physicalDevices[0].features.samplerAnisotropy != 0;
		features.samplerAnisotropy = anisotropy ? VK_TRUE : VK_FALSE; // textures on surfaces that are seen from the side
		const(char)*[6] extensionStorage;
		extensionStorage[0] = "VK_KHR_swapchain";
		extensionStorage[1] = "VK_KHR_acceleration_structure";
		extensionStorage[2] = "VK_KHR_ray_query";
		extensionStorage[3] = "VK_KHR_spirv_1_4";
		extensionStorage[4] = "VK_KHR_deferred_host_operations";
		extensionStorage[5] = "VK_KHR_shader_float_controls";
		if (rtSupported) {
			VkPhysicalDeviceVulkan12Features features12;
			features12.sType = VkStructureType.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
			features12.bufferDeviceAddress = VK_TRUE;
			features12.descriptorIndexing = VK_TRUE;
			VkPhysicalDeviceRayQueryFeaturesKHR rayQueryFeatures;
			rayQueryFeatures.sType = VkStructureType.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR;
			rayQueryFeatures.rayQuery = VK_TRUE;
			VkPhysicalDeviceAccelerationStructureFeaturesKHR asFeatures;
			asFeatures.sType = VkStructureType.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR;
			asFeatures.accelerationStructure = VK_TRUE;
			device = Device(instance.physicalDevices[0], features, layers, extensionStorage[0 .. 6], array(createQueue(0, 1)), features12, rayQueryFeatures, asFeatures);
		} else {
			device = Device(instance.physicalDevices[0], features, layers, extensionStorage[0 .. 1], array(createQueue(0, 1)));
		}
		cmdPool = device.createCommandPool(0, VkCommandPoolCreateFlagBits.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT);
		enum primary = VkCommandBufferLevel.VK_COMMAND_BUFFER_LEVEL_PRIMARY;
		setupCommands = cmdPool.allocateCommandBuffer(primary);
		memoryAllocator.device = &device;
		queue = &device.queues[0];
		setupFence = device.createFence();
		foreach (ref s; slots) {
			s.scene = cmdPool.allocateCommandBuffer(primary);
			s.output = cmdPool.allocateCommandBuffer(primary);
			s.fence = device.createFence();
			s.imageReady = Semaphore(device);
		}
		slot = &slots[0];
		flagsInfo.sType = VkStructureType.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO;
		flagsInfo.flags = VkMemoryAllocateFlagBits.VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT;

		enum string vertSource = import("raster_vert.spv");
		enum string fragSource = import("raster_frag.spv");
		vertShader = device.createShader(vertSource);
		fragShader = device.createShader(fragSource);
		foreach (ref s; slots) {
			createBuffer(s.frameBuffer, FrameParams.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT, false, 256);
			createBuffer(s.instances, maxInstances * InstanceData.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, false, 16);
		}
		createRenderPass();
		initQueries();
		// (detail.glsl keeps the texels sharp when they are near)
		auto repeat = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_REPEAT;
		textureSampler = Sampler(device, VkFilter.VK_FILTER_LINEAR, VkFilter.VK_FILTER_LINEAR, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_LINEAR,
			repeat, repeat, repeat, 0, anisotropy ? VK_TRUE : VK_FALSE, anisotropy ? 8 : 1, VK_FALSE, VkCompareOp.VK_COMPARE_OP_ALWAYS, 0, maxTextureLevels, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);
		initTaa();
		initHud();
		initLighting();

		if (rtSupported) {
			initPathTracer();
		}
		surface = window.createVulkanSurface(instance);
		initialized = true;
		int w, h;
		glfwGetFramebufferSize(window.window, &w, &h);
		createSwapchain(w, h);

		// the creatures are meshes with a fixed size
		foreach (ref s; slots) {
			s.creatures = createMeshWithCapacity(null, 0, maxPlayerVertices);
			s.held = createMeshWithCapacity(null, 0, maxHeldVertices);
			s.creatures.dynamic = s.held.dynamic = true;
			if (!rtSupported) continue;
			createBuffer(s.creaturesBefore, maxPlayerVertices * Vertex.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, false, 16);
			createBuffer(s.heldBefore, maxHeldVertices * Vertex.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, false, 16);
		}
		return true;
	}

	private void initQueries() {
		uint bits = instance.physicalDevices[0].queueFamilyProperties[0].timestampValidBits;
		canMeasure = bits > 0;
		if (!canMeasure) return;
		timestampMask = bits >= 64 ? ulong.max : (1UL << bits) - 1;
		foreach (ref s; slots) s.queries = QueryPool(device, VkQueryType.VK_QUERY_TYPE_TIMESTAMP, GpuPass.count * 2, 0);
	}

	// for uploads that happen rarely: the commands until endSetup are finished when that returns
	private void beginSetup() {
		cmdBuffer = &setupCommands;
		cmdBuffer.begin();
	}
	private void endSetup() {
		cmdBuffer.end();
		queue.submit(array(cmdBuffer.commandBuffer), [], [], 0, setupFence);
		setupFence.wait();
		setupFence.reset();
		cmdBuffer.reset();
	}

	private static bool envFlagSet(const(char)* name) {
		import core.stdc.stdlib : getenv;
		const(char)* v = getenv(name);
		return v !is null && v[0] != 0 && v[0] != '0';
	}

	private void createRenderPass() {
		auto depthRef = VkAttachmentReference(2, VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
		// the scene is rendered into images that the anti aliasing pass reads, they stay in the general layout
		renderPass = device.createRenderPass(
			array(
				VkAttachmentDescription(
					0,
					VkFormat.VK_FORMAT_R16G16B16A16_SFLOAT,
					VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED,
					VkImageLayout.VK_IMAGE_LAYOUT_GENERAL
				),
				VkAttachmentDescription(
					0,
					VkFormat.VK_FORMAT_R32_SFLOAT,
					VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED,
					VkImageLayout.VK_IMAGE_LAYOUT_GENERAL
				),
				VkAttachmentDescription(
					0,
					VkFormat.VK_FORMAT_D32_SFLOAT,
					VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED,
					VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL
				)
			),
			array(
				subpassDescription(
					[],
					array(
						VkAttachmentReference(0, VkImageLayout.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL),
						VkAttachmentReference(1, VkImageLayout.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)
					),
					[],
					&depthRef,
					[]
				)
			),
			[]
		);
	}

	private void initTaa() {
		enum string taaSource = import("taa_comp.spv");
		taaShader = device.createShader(taaSource);
		enum compute = VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT;
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		taaSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, image, 1, compute, null), // scene color
			VkDescriptorSetLayoutBinding(1, image, 1, compute, null), // scene depth
			VkDescriptorSetLayoutBinding(2, image, 1, compute, null), // history that is written
			VkDescriptorSetLayoutBinding(3, image, 1, compute, null), // swapchain image
			VkDescriptorSetLayoutBinding(4, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1, compute, null),
			VkDescriptorSetLayoutBinding(5, VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, compute, null), // history of the last frame
			VkDescriptorSetLayoutBinding(6, image, 1, compute, null) // motion
		));
		taaPool = device.createDescriptorPool(0, framesInFlight, array(
			VkDescriptorPoolSize(image, 5 * framesInFlight),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, framesInFlight),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, framesInFlight)
		));
		foreach (ref s; slots) s.taaSet = taaPool.allocateSet(taaSetLayout);
		auto clamp = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
		historySampler = Sampler(device, VkFilter.VK_FILTER_LINEAR, VkFilter.VK_FILTER_LINEAR, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_NEAREST,
			clamp, clamp, clamp, 0, VK_FALSE, 1, VK_FALSE, VkCompareOp.VK_COMPARE_OP_ALWAYS, 0, 0, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);
		taaLayout = device.createPipelineLayout(array(taaSetLayout), []);
		taaPipeline = device.createComputePipeline(taaShader, "main", taaLayout, [], 0, null, null);
	}

	// shadow map and the descriptors and layouts of the rasterizer
	private void initLighting() {
		enum string waterSource = import("water_frag.spv");
		enum string shadowSource = import("shadow_vert.spv");
		enum string skyVertSource = import("sky_vert.spv");
		enum string skyFragSource = import("sky_frag.spv");
		skyVertShader = device.createShader(skyVertSource);
		skyFragShader = device.createShader(skyFragSource);
		skyLayout = device.createPipelineLayout([], array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, SkyPush.sizeof)));
		waterShader = device.createShader(waterSource);
		enum string waterAbsorbSource = import("water_absorb_frag.spv");
		waterAbsorbShader = device.createShader(waterAbsorbSource);
		shadowShader = device.createShader(shadowSource);

		auto format = VkFormat.VK_FORMAT_D32_SFLOAT;
		auto readLayout = VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
		auto depthRef = VkAttachmentReference(0, VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
		enum depthStages = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
		shadowRenderPass = device.createRenderPass(
			array(
				VkAttachmentDescription(
					0,
					format,
					VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED,
					readLayout
				)
			),
			array(subpassDescription([], [], [], &depthRef, [])),
			array(
				VkSubpassDependency(VK_SUBPASS_EXTERNAL, 0,
					VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, depthStages,
					VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, VkAccessFlagBits.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT, 0),
				VkSubpassDependency(0, VK_SUBPASS_EXTERNAL,
					depthStages, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
					VkAccessFlagBits.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, 0)
			)
		);
		shadowImage = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(shadowMapSize, shadowMapSize, 1), 1, 1, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, VkImageUsageFlagBits.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		memoryAllocator.allocate(shadowImage, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		shadowView = ImageView(device, shadowImage, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, identityMapping(), VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, 0, 1));
		shadowFramebuffer = shadowRenderPass.createFramebuffer(array(shadowView.imageView), shadowMapSize, shadowMapSize, 1);
		// nearest filtering, the shader compares the depth itself
		auto clamp = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
		shadowSampler = Sampler(device, VkFilter.VK_FILTER_NEAREST, VkFilter.VK_FILTER_NEAREST, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_NEAREST,
			clamp, clamp, clamp, 0, VK_FALSE, 1, VK_FALSE, VkCompareOp.VK_COMPARE_OP_ALWAYS, 0, 0, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);
		foreach (ref s; slots) createBuffer(s.shadowParams, ShadowParams.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT, false, 256);

		enum uniform = VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		enum sampled = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		enum fragment = VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;
		rasterSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, uniform, 1, fragment, null),
			VkDescriptorSetLayoutBinding(1, sampled, 1, fragment, null),
			VkDescriptorSetLayoutBinding(2, sampled, 1, fragment, null), // textures
			VkDescriptorSetLayoutBinding(3, sampled, 1, fragment, null) // normal maps
		));
		rasterPool = device.createDescriptorPool(0, framesInFlight, array(VkDescriptorPoolSize(uniform, framesInFlight), VkDescriptorPoolSize(sampled, 3 * framesInFlight)));
		foreach (ref s; slots) s.rasterSet = rasterPool.allocateSet(rasterSetLayout);
		rasterLayout = device.createPipelineLayout(array(rasterSetLayout), array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, RasterPush.sizeof)));
		shadowLayout = device.createPipelineLayout([], array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 16)));
		createShadowPipeline();
	}

	// depth only, positions from the light
	private void createShadowPipeline() {
		auto vertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, shadowShader, "main", [], 0, null);
		auto vertexInput = vertexInputState(vertexBindings[0 .. 2], vertexAttributes[0 .. 13]);
		auto inputAssembly = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, false);
		auto viewport = VkViewport(0.0f, 0.0f, shadowMapSize, shadowMapSize, 0.0f, 1.0f);
		auto scissor = VkRect2D(VkOffset2D(0, 0), VkExtent2D(shadowMapSize, shadowMapSize));
		auto viewportInfo = viewportState(array(viewport), array(scissor));
		// the depth bias keeps lit surfaces from shadowing themselves
		auto rasterization = rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, VkCullModeFlagBits.VK_CULL_MODE_NONE, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, true, 1.25f, 0, 1.75f, 1);
		auto multisample = multisampleState(VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, false, 0, [], false, false);
		auto depthStencil = depthStencilState(true, true, VkCompareOp.VK_COMPARE_OP_LESS_OR_EQUAL, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		shadowPipeline = shadowRenderPass.createGraphicsPipeline(vertStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, depthStencil, shadowLayout);
	}

	private void initHud() {
		enum string vertSource = import("hud_vert.spv");
		enum string fragSource = import("hud_frag.spv");
		hudVertShader = device.createShader(vertSource);
		hudFragShader = device.createShader(fragSource);
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		hudSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, image, 1, VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, null) // font
		));
		hudPool = device.createDescriptorPool(0, 1, array(VkDescriptorPoolSize(image, 1)));
		hudSet = hudPool.allocateSet(hudSetLayout);
		hudLayout = device.createPipelineLayout(array(hudSetLayout), array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 2)));
		foreach (ref s; slots) createBuffer(s.hudVertices, maxHudVertices * HudVertex.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, false, 16);

		// draws over the image the anti aliasing pass has written and hands it to the presentation engine
		hudRenderPass = device.createRenderPass(
			array(
				VkAttachmentDescription(
					0,
					VkFormat.VK_FORMAT_B8G8R8A8_UNORM,
					VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_LOAD,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE,
					VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
					VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
					VkImageLayout.VK_IMAGE_LAYOUT_GENERAL,
					VkImageLayout.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR
				)
			),
			array(
				subpassDescription(
					[],
					array(VkAttachmentReference(0, VkImageLayout.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)),
					[],
					null,
					[]
				)
			),
			array(
				VkSubpassDependency(
					VK_SUBPASS_EXTERNAL,
					0,
					VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
					VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
					VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT,
					VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
					0
				)
			)
		);
		loadFontTexture();
	}

	// uploads the bitmap font and leaves it in the general layout, the fragment shader reads it as a storage image
	private void loadFontTexture() {
		enum string pngData = import("free_pixel_regular_16test.PNG");
		auto png = Png(pngData);
		assert(png.content !is null && png.byteCount == 4, "the font texture must be an rgba png");
		size_t size = png.width * png.height * 4;

		AllocatedResource!Buffer staging;
		createBuffer(staging, size, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, false, 16);
		writeBuffer(staging, png.content, size);

		auto format = VkFormat.VK_FORMAT_R8G8B8A8_UNORM;
		auto range = VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1);
		fontImage = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(png.width, png.height, 1), 1, 1, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, VkImageUsageFlagBits.VK_IMAGE_USAGE_STORAGE_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		memoryAllocator.allocate(fontImage, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);

		beginSetup();
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT,
			0, [], [],
			array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, fontImage.image, range))
		);
		cmdBuffer.copyBufferToImage(staging, fontImage, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, 0, png.width, png.height, VkImageSubresourceLayers(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1), VkOffset3D(0, 0, 0), VkExtent3D(png.width, png.height, 1));
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
			0, array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT)), [], []
		);
		endSetup();
		staging.destroy();

		fontView = ImageView(device, fontImage, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, identityMapping(), range);
		VkSampler noSampler = null;
		hudSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, 0, 1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, noSampler, fontView, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL)
		));
	}

	// loads the images of a set when it is needed for the first time
	private void useTextures(int set) {
		if (texturesLoaded[set]) return;
		texturesLoaded[set] = true;
		loadTextures(textures[set][0], set, false);
		loadTextures(textures[set][1], set, true);
	}

	private void loadTextures(ref TextureArray to, int set, bool normals) {
		TextureData data;
		data.load(set, normals);
		assert(data.ok, "an image in textures/ has the wrong size");
		AllocatedResource!Buffer staging;
		createBuffer(staging, data.pixels.length, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, false, 16);
		writeBuffer(staging, data.pixels.ptr, data.pixels.length);

		// colors are stored as sRGB, the gpu converts them
		auto format = normals ? VkFormat.VK_FORMAT_R8G8B8A8_UNORM : VkFormat.VK_FORMAT_R8G8B8A8_SRGB;
		uint size = tileSize(set), levels = levelCount(set);
		auto range = VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, levels, 0, textureLayers);
		to.image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(size, size, 1), levels, textureLayers, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		memoryAllocator.allocate(to.image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		beginSetup();
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, 0, [], [],
			array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, to.image.image, range))
		);
		foreach (level; 0 .. levels) {
			cmdBuffer.copyBufferToImage(staging, to.image, VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, data.offsets[level], 0, 0,
				VkImageSubresourceLayers(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, level, 0, textureLayers), VkOffset3D(0, 0, 0), VkExtent3D(size >> level, size >> level, 1));
		}
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, [], [],
			array(imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, to.image.image, range))
		);
		endSetup();
		to.view = ImageView(device, to.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D_ARRAY, format, identityMapping(), range);
	}

	private void initPathTracer() {
		static foreach (i; 0 .. cast(int) TracePass.count) {{
			enum string code = import(traceShaderNames[i] ~ "_comp.spv");
			traceShaders[i] = device.createShader(code);
		}}
		enum string gbufferVert = import("gbuffer_vert.spv");
		enum string gbufferFrag = import("gbuffer_frag.spv");
		enum string gbufferWater = import("gbuffer_water_frag.spv");
		gbufferVertShader = device.createShader(gbufferVert);
		gbufferFragShader = device.createShader(gbufferFrag);
		gbufferWaterShader = device.createShader(gbufferWater);

		enum compute = VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT;
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		enum storage = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		enum uniform = VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		enum sampled = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		enum structure = VkDescriptorType.VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR;
		// see shaders/common.glsl, trace.glsl, lights.glsl, cache.glsl, random.glsl and direct.comp
		VkDescriptorSetLayoutBinding[28] bindings;
		uint images = 0;
		foreach (uint i; 0 .. bindings.length) {
			VkDescriptorType type = image;
			uint count = 1;
			switch (i) {
				case 0: type = structure; break;
				case 1, 21, 22, 23, 24, 26, 27: type = storage; break;
				case 9: type = uniform; break;
				case 11, 12: type = sampled; break;
				case 2, 3, 10, 13, 14, 15, 16, 17, 18, 19: count = 2; break;
				default: break;
			}
			if (type == image) images += count;
			bindings[i] = VkDescriptorSetLayoutBinding(i, type, count, compute, null);
		}
		traceSetLayout = device.createDescriptorSetLayout(bindings[]);
		tracePool = device.createDescriptorPool(0, framesInFlight, array(
			VkDescriptorPoolSize(structure, framesInFlight),
			VkDescriptorPoolSize(storage, 7 * framesInFlight),
			VkDescriptorPoolSize(uniform, framesInFlight),
			VkDescriptorPoolSize(sampled, 2 * framesInFlight),
			VkDescriptorPoolSize(image, images * framesInFlight)
		));
		traceLayout = device.createPipelineLayout(array(traceSetLayout), array(VkPushConstantRange(compute, 0, PassPush.sizeof)));
		foreach (i; 0 .. cast(int) TracePass.count) {
			tracePipelines[i] = device.createComputePipeline(traceShaders[i], "main", traceLayout, [], 0, null, null);
		}

		enum fragment = VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;
		gbufferSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, uniform, 1, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | fragment, null),
			VkDescriptorSetLayoutBinding(1, sampled, 1, fragment, null), // textures
			VkDescriptorSetLayoutBinding(2, sampled, 1, fragment, null) // normal maps
		));
		gbufferPool = device.createDescriptorPool(0, framesInFlight, array(VkDescriptorPoolSize(uniform, framesInFlight), VkDescriptorPoolSize(sampled, 2 * framesInFlight)));
		gbufferLayout = device.createPipelineLayout(array(gbufferSetLayout), []);
		createGbufferPass();

		enum usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
		createDeviceBuffer(lightBuffer, maxLights * Light.sizeof, usage, 16);
		createDeviceBuffer(cellBuffer, cellElements * uint.sizeof, usage, 16);
		createDeviceBuffer(cacheBuffer, cacheEntries * cacheEntrySize, usage, 16);
		enum string noise = import("blue_noise.bin");
		createDeviceBuffer(noiseBuffer, noise.length, usage, 16);
		grid.initialize();
		foreach (ref s; slots) {
			s.traceSet = tracePool.allocateSet(traceSetLayout);
			s.gbufferSet = gbufferPool.allocateSet(gbufferSetLayout);
			createBuffer(s.lightUpload, maxLights * Light.sizeof + cellElements * uint.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, false, 16);
			createBuffer(s.tlasInstances, maxInstances * VkAccelerationStructureInstanceKHR.sizeof,
				VkBufferUsageFlagBits.VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR, true, 16);
			createBuffer(s.meshTable, maxInstances * ulong.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, false, 16);
		}
		AllocatedResource!Buffer staging;
		createBuffer(staging, noise.length, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, false, 16);
		writeBuffer(staging, noise.ptr, noise.length);
		beginSetup();
		cmdBuffer.copyBuffer(staging, 0, noiseBuffer, 0, noise.length);
		cmdBuffer.fillBuffer(cacheBuffer, 0u);
		endSetup();
		staging.destroy();
		tlas = Tlas(device, memoryAllocator);
		tlas.create(slots[0].tlasInstances.getDeviceAddress(), maxInstances);
	}

	// ---- buffers ----

	// for the processor and the gpu
	private void createBuffer(ref AllocatedResource!Buffer buffer, size_t size, VkBufferUsageFlags usage, bool deviceAddress, VkDeviceSize alignment) {
		buffer = AllocatedResource!Buffer(device.createBuffer(0, size, usage));
		VkMemoryPropertyFlags props = VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
		if (deviceAddress) {
			memoryAllocator.allocateAligned(buffer, props, alignment, flagsInfo);
		} else {
			memoryAllocator.allocateAligned(buffer, props, alignment);
		}
	}

	// only for the gpu
	private void createDeviceBuffer(ref AllocatedResource!Buffer buffer, size_t size, VkBufferUsageFlags usage, VkDeviceSize alignment) {
		buffer = AllocatedResource!Buffer(device.createBuffer(0, size, usage));
		memoryAllocator.allocateAligned(buffer, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, alignment, flagsInfo);
	}

	private void writeBuffer(ref AllocatedResource!Buffer buffer, const(void)* data, size_t size) {
		if (size == 0) return;
		Memory* memory = &cast(Memory) buffer.allocatedMemory.allocatorList.memory;
		void* p = memory.map(buffer.allocatedMemory.allocation.offset, size);
		memcpy(p, data, size);
		memory.unmap();
	}

	// ---- meshes ----

	void createMesh(MeshHandle handle, const(Vertex)[] vertices) {
		if (handle >= byHandle.length) byHandle.resize(handle + handle / 2 + 64);
		byHandle[handle] = createMeshWithCapacity(vertices.ptr, cast(uint) vertices.length, cast(uint) vertices.length);
	}

	// A mesh that was just created is the new version of a chunk. blocksChanged: false if the chunk was only loaded, or
	// meshed again because of a neighbour. Then the radiance cache does not have to forget anything
	void chunkChanged(MeshHandle handle, const(Light)[] lamps, int cx, int cz, bool blocksChanged) {
		if (!rtSupported) return;
		meshesChanged = true;
		GpuMesh* m = find(handle);
		if (lamps.length > 0) {
			m.lamps = cast(Light*) malloc(lamps.length * Light.sizeof);
			memcpy(m.lamps, lamps.ptr, lamps.length * Light.sizeof);
			m.lampCount = cast(uint) lamps.length;
			foreach (ref l; lamps) grid.add(l);
		}
		if (!blocksChanged) return;
		uint c = GpuChange.valid | (cx & 63) << 8 | (cz & 63) << 16;
		foreach (known; changes[0 .. changeCount]) {
			if (known == c) return;
		}
		if (changeCount == changes.length) everythingChanged = true;
		else changes[changeCount++] = c;
	}

	private GpuMesh* find(MeshHandle handle) {
		return handle < byHandle.length ? byHandle[handle] : null;
	}

	private GpuMesh* createMeshWithCapacity(const(Vertex)* vertices, uint count, uint capacity) {
		GpuMesh* m = cast(GpuMesh*) malloc(GpuMesh.sizeof);
		emplace(m);
		m.vertexCount = count;
		m.capacity = capacity;
		VkBufferUsageFlags usage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT;
		if (rtSupported) {
			usage |= VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR;
		}
		createBuffer(m.vertexBuffer, capacity * Vertex.sizeof, usage, rtSupported, 16);
		meshBytes += capacity * Vertex.sizeof;
		meshCount++;
		if (count > 0) writeBuffer(m.vertexBuffer, vertices, count * Vertex.sizeof);
		// register
		size_t slot = meshes.length;
		foreach (i; 0 .. meshes.length) {
			if (meshes[i] is null) {
				slot = i;
				break;
			}
		}
		if (slot == meshes.length) meshes.resize(slot + 1);
		meshes[slot] = m;
		m.listIndex = cast(uint) slot;
		return m;
	}

	void destroyMesh(MeshHandle handle) {
		GpuMesh* m = find(handle);
		if (m is null) return;
		byHandle[handle] = null;
		foreach (ref l; m.lamps[0 .. m.lampCount]) grid.remove(l);
		foreach (i; 0 .. pendingCount) {
			if (pending[i] is m) pending[i] = null;
		}
		meshes[m.listIndex] = null;
		slot.garbage.add(m);
	}

	private void freeMesh(GpuMesh* m) {
		meshBytes -= m.capacity * Vertex.sizeof;
		meshCount--;
		if (m.lamps !is null) free(m.lamps);
		destroy(*m); // (m.destroy() would only set the pointer to null)
		free(m);
	}

	private void setupBlas(GpuMesh* m) {
		VkAccelerationStructureGeometryTrianglesDataKHR triangles;
		triangles.sType = VkStructureType.VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_TRIANGLES_DATA_KHR;
		triangles.vertexFormat = VkFormat.VK_FORMAT_R32G32B32_SFLOAT;
		triangles.vertexData.deviceAddress = m.vertexBuffer.getDeviceAddress();
		triangles.vertexStride = Vertex.sizeof;
		triangles.maxVertex = m.capacity - 1;
		triangles.indexType = VkIndexType.VK_INDEX_TYPE_NONE_KHR;
		m.geometry.sType = VkStructureType.VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_GEOMETRY_KHR;
		m.geometry.geometryType = VkGeometryTypeKHR.VK_GEOMETRY_TYPE_TRIANGLES_KHR;
		m.geometry.geometry.triangles = triangles;
		m.geometry.flags = VkGeometryFlagBitsKHR.VK_GEOMETRY_OPAQUE_BIT_KHR;
		m.rangeInfo.primitiveCount = m.capacity / 3;

		VkAccelerationStructureBuildGeometryInfoKHR buildInfo;
		fillBuildInfo(m, buildInfo);
		m.sizeInfo = device.getAccelerationStructureBuildSizesKHR(
			VkAccelerationStructureBuildTypeKHR.VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR,
			&buildInfo,
			&m.rangeInfo.primitiveCount
		);
		createDeviceBuffer(m.blasBuffer, m.sizeInfo.accelerationStructureSize,
			VkBufferUsageFlagBits.VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR, 256);
		m.blas = device.createAccelerationStructure(VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR, m.sizeInfo.accelerationStructureSize, 0, m.blasBuffer.buffer, 0);
		m.blasAddress = m.blasBuffer.getDeviceAddress();
		createDeviceBuffer(m.scratch, m.sizeInfo.buildScratchSize + 256,
			VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, 256);
	}

	private void fillBuildInfo(GpuMesh* m, ref VkAccelerationStructureBuildGeometryInfoKHR buildInfo) {
		buildInfo.sType = VkStructureType.VK_STRUCTURE_TYPE_ACCELERATION_STRUCTURE_BUILD_GEOMETRY_INFO_KHR;
		buildInfo.flags = m.dynamic ? VkBuildAccelerationStructureFlagBitsKHR.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT_KHR
			: VkBuildAccelerationStructureFlagBitsKHR.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT_KHR;
		buildInfo.geometryCount = 1;
		buildInfo.pGeometries = &m.geometry;
		buildInfo.mode = VkBuildAccelerationStructureModeKHR.VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR;
		buildInfo.type = VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR;
	}

	// acceleration structures are created when a mesh is first needed by the path tracer, the build is
	// recorded into the next frame
	private void ensureBlas(GpuMesh* m) {
		if (m.blasReady) return;
		m.blasReady = true;
		setupBlas(m);
		if (!m.dynamic) {
			if (pending.length <= pendingCount) pending.resize(pendingCount + 64);
			pending[pendingCount++] = m;
		}
	}

	// records the build into the command buffer
	private void buildBlas(GpuMesh* m) {
		VkAccelerationStructureBuildGeometryInfoKHR buildInfo;
		fillBuildInfo(m, buildInfo);
		buildInfo.dstAccelerationStructure = m.blas;
		VkDeviceAddress address = m.scratch.getDeviceAddress();
		address = (address + 255) & ~cast(VkDeviceAddress) 255;
		buildInfo.scratchData.deviceAddress = address;
		m.rangeInfo.primitiveCount = m.vertexCount / 3;
		cmdBuffer.buildAccelerationStructures((&buildInfo)[0 .. 1], array(&m.rangeInfo));
	}

	// ---- per frame data ----

	// replaces the vertices of a mesh that is different in every frame
	private void setVertices(GpuMesh* m, const(Vertex)[] vertices) {
		// (whole triangles)
		m.vertexCount = cast(uint) (vertices.length > m.capacity ? m.capacity / 3 * 3 : vertices.length);
		writeBuffer(m.vertexBuffer, vertices.ptr, m.vertexCount * Vertex.sizeof);
	}

	// the heads up display of the next frame
	private void setHud(const(HudVertex)[] vertices) {
		hudVertexCount = cast(uint) (vertices.length > maxHudVertices ? maxHudVertices : vertices.length);
		writeBuffer(slot.hudVertices, vertices.ptr, hudVertexCount * HudVertex.sizeof);
	}

	// ---- swapchain ----

	void resize(int width, int height) {
		if (width <= 0 || height <= 0) return;
		vkDeviceWaitIdle(device.device);
		finishAll();
		// nobody will wait for this image any more
		if (haveImage) slot.imageReady = Semaphore(device);
		haveImage = false;
		needsResize = false;
		createSwapchain(width, height);
	}

	private void createSwapchain(int width, int height) {
		capabilities = instance.physicalDevices[0].getSurfaceCapabilities(surface);
		if (capabilities.maxImageExtent.width == 0 || capabilities.maxImageExtent.height == 0) {
			needsResize = true; // minimized
			return;
		}
		hudFramebuffers.resize(0);
		renderDone.resize(0);
		foreach (ref b; gbufferFramebuffers) b.destroy();
		gbufferPipeline.destroy();
		gbufferWaterPipeline.destroy();
		hudPipeline.destroy();
		swapchainViews.resize(0);
		sceneFramebuffer.destroy();
		depthView.destroy();
		depthImage.destroy();
		rasterPipeline.destroy();
		waterAbsorbPipeline.destroy();
		waterPipeline.destroy();
		skyPipeline.destroy();
		destroyTargets();

		extent.width = cast(uint) width;
		extent.height = cast(uint) height;
		if (extent.width < capabilities.minImageExtent.width) extent.width = capabilities.minImageExtent.width;
		if (extent.height < capabilities.minImageExtent.height) extent.height = capabilities.minImageExtent.height;
		if (extent.width > capabilities.maxImageExtent.width) extent.width = capabilities.maxImageExtent.width;
		if (extent.height > capabilities.maxImageExtent.height) extent.height = capabilities.maxImageExtent.height;
		uint imageCount = 3;
		if (imageCount < capabilities.minImageCount) imageCount = capabilities.minImageCount;
		if (capabilities.maxImageCount != 0 && imageCount > capabilities.maxImageCount) imageCount = capabilities.maxImageCount;

		auto oldSwapchain = swapchain.swapchain;
		swapchain.swapchain = null;
		swapchain = device.createSwapchain(
			surface,
			imageCount,
			VkFormat.VK_FORMAT_B8G8R8A8_UNORM,
			VkColorSpaceKHR.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
			extent,
			1,
			VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_STORAGE_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT,
			VkSharingMode.VK_SHARING_MODE_EXCLUSIVE,
			[],
			VkSurfaceTransformFlagBitsKHR.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
			VkCompositeAlphaFlagBitsKHR.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
			VkPresentModeKHR.VK_PRESENT_MODE_FIFO_KHR,
			true,
			oldSwapchain
		);
		if (oldSwapchain != null) {
			vkDestroySwapchainKHR(device.device, oldSwapchain, null);
		}

		renderExtent.width = cast(uint) (extent.width * settings.scale);
		renderExtent.height = cast(uint) (extent.height * settings.scale);
		if (renderExtent.width < 16) renderExtent.width = 16;
		if (renderExtent.height < 16) renderExtent.height = 16;
		if (renderExtent.width > extent.width) renderExtent.width = extent.width;
		if (renderExtent.height > extent.height) renderExtent.height = extent.height;

		depthImage = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, VkFormat.VK_FORMAT_D32_SFLOAT, VkExtent3D(renderExtent.width, renderExtent.height, 1), 1, 1, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, VkImageUsageFlagBits.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		memoryAllocator.allocate(depthImage, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		depthView = ImageView(device, depthImage, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, VkFormat.VK_FORMAT_D32_SFLOAT, identityMapping(), VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, 0, 1));

		swapchainViews.resize(swapchain.images.length);
		foreach (i; 0 .. swapchain.images.length) {
			swapchainViews[i] = ImageView(device, swapchain.images[i], VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, VkFormat.VK_FORMAT_B8G8R8A8_UNORM, identityMapping(), VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1));
		}
		createTargets();
		sceneFramebuffer = renderPass.createFramebuffer(array(targets[Target.sceneColor].view.imageView, targets[Target.sceneDepth].view.imageView, depthView.imageView), renderExtent.width, renderExtent.height, 1);
		createRasterPipeline();
		if (rtSupported) createGbuffer();
		renderDone.resize(swapchain.images.length);
		foreach (i; 0 .. swapchain.images.length) renderDone[i] = Semaphore(device);
		hudFramebuffers.resize(swapchain.images.length);
		foreach (i; 0 .. swapchain.images.length) {
			hudFramebuffers[i] = hudRenderPass.createFramebuffer(array(swapchainViews[i].imageView), extent.width, extent.height, 1);
		}
		createHudPipeline();
	}

	private void destroyTargets() {
		foreach (i; 0 .. cast(int) Target.count) {
			targets[i].view.destroy();
			targets[i].image.destroy();
		}
	}

	private void createTargets() {
		foreach (i; 0 .. cast(int) Target.count) {
			if (i < firstSharedTarget && !rtSupported) continue;
			if (i == Target.taa0 || i == Target.taa1) createTarget(i, extent.width, extent.height);
			else if (i == Target.gradient0 || i == Target.gradient1) createTarget(i, (renderExtent.width + 2) / 3, (renderExtent.height + 2) / 3);
			else if (i == Target.reference) createTarget(i, 1, 1);
			else createTarget(i, renderExtent.width, renderExtent.height);
		}
		referenceWidth = 1;
		reservoirCount = 0;
		havePrevCamera = false;
	}

	private void createTarget(int i, uint w, uint h) {
		enum Usage = VkImageUsageFlagBits.VK_IMAGE_USAGE_STORAGE_BIT;
		VkFormat format = targetFormat(i);
		VkImageUsageFlags usage = Usage;
		if (isAttachment(i)) usage |= VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
		if (i == Target.sceneColor) usage |= VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
		if (i == Target.taa0 || i == Target.taa1) usage |= VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT;
		TargetImage* t = &targets[i];
		t.view.destroy();
		t.image.destroy();
		t.image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(w, h, 1), 1, 1, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, usage, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		memoryAllocator.allocate(t.image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		t.view = ImageView(device, t.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, identityMapping(), VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1));
		t.needsInit = true;
	}

	// what is only needed with some settings gets its full size when they are used
	private void createOptional() {
		if (!rtSupported) return;
		bool wide = settings.pathTracing && settings.reference.samples > 0 && referenceWidth != renderExtent.width;
		bool reuses = settings.pathTracing && (settings.features & (PathFeature.temporalReuse | PathFeature.spatialReuse)) != 0;
		uint wanted = reuses ? renderExtent.width * renderExtent.height : 1;
		bool more = reservoirCount < wanted;
		if (!wide && !more) return;
		vkDeviceWaitIdle(device.device);
		if (wide) {
			referenceWidth = renderExtent.width;
			createTarget(Target.reference, renderExtent.width, renderExtent.height);
		}
		if (more) {
			reservoirCount = wanted;
			foreach (ref r; reservoirs) createDeviceBuffer(r, wanted * 16, VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, 16);
			discardHistory = true;
		}
	}

	private static VkComponentMapping identityMapping() {
		return VkComponentMapping(
			VkComponentSwizzle.VK_COMPONENT_SWIZZLE_IDENTITY,
			VkComponentSwizzle.VK_COMPONENT_SWIZZLE_IDENTITY,
			VkComponentSwizzle.VK_COMPONENT_SWIZZLE_IDENTITY,
			VkComponentSwizzle.VK_COMPONENT_SWIZZLE_IDENTITY
		);
	}

	private void createRasterPipeline() {
		auto vertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, vertShader, "main", [], 0, null);
		auto fragStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, fragShader, "main", [], 0, null);
		auto vertexInput = vertexInputState(vertexBindings[0 .. 2], vertexAttributes[0 .. 13]);
		auto inputAssembly = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, false);
		auto viewport = VkViewport(0.0f, 0.0f, renderExtent.width, renderExtent.height, 0.0f, 1.0f);
		auto scissor = VkRect2D(VkOffset2D(0, 0), renderExtent);
		auto viewportInfo = viewportState(array(viewport), array(scissor));
		auto rasterization = rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, VkCullModeFlagBits.VK_CULL_MODE_NONE, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, false, 0, 0, 0, 1);
		auto multisample = multisampleState(VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, false, 0, [], false, false);
		VkPipelineColorBlendAttachmentState blendAttachment;
		blendAttachment.blendEnable = VK_FALSE;
		blendAttachment.colorWriteMask = 0xf;
		auto blend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(blendAttachment, blendAttachment), [0.0, 0.0, 0.0, 0.0]);
		auto depthStencil = depthStencilState(true, true, VkCompareOp.VK_COMPARE_OP_LESS, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		rasterPipeline = renderPass.createGraphicsPipeline(vertStage, fragStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, blend, depthStencil, rasterLayout);

		// Water: same vertices, two passes over the opaque blocks. The first one multiplies them with what gets
		// through the water (per color), the second one adds the light of the water: new + old * (1 - new)
		auto absorbStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, waterAbsorbShader, "main", [], 0, null);
		VkPipelineColorBlendAttachmentState multiply = blendAttachment;
		multiply.blendEnable = VK_TRUE;
		multiply.srcColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		multiply.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_SRC_COLOR;
		multiply.colorBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		multiply.srcAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		multiply.dstAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		multiply.alphaBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		VkPipelineColorBlendAttachmentState untouched = blendAttachment; // the distance for the anti aliasing
		untouched.colorWriteMask = 0;
		auto absorbBlend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(multiply, untouched), [0.0, 0.0, 0.0, 0.0]);
		waterAbsorbPipeline = renderPass.createGraphicsPipeline(vertStage, absorbStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, absorbBlend, depthStencil, rasterLayout);

		auto waterStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, waterShader, "main", [], 0, null);
		VkPipelineColorBlendAttachmentState add = multiply;
		add.srcColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		add.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR;
		add.srcAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		add.dstAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		auto waterBlend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(add, blendAttachment), [0.0, 0.0, 0.0, 0.0]);
		// only the nearest surface, which the first pass left in the depth buffer
		auto sameDepth = depthStencilState(true, false, VkCompareOp.VK_COMPARE_OP_LESS_OR_EQUAL, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		waterPipeline = renderPass.createGraphicsPipeline(vertStage, waterStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, waterBlend, sameDepth, rasterLayout);

		// sky: drawn first, without vertices and without touching the depth buffer
		auto skyVertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, skyVertShader, "main", [], 0, null);
		auto skyFragStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, skyFragShader, "main", [], 0, null);
		auto noVertices = vertexInputState([], []);
		auto noDepth = depthStencilState(false, false, VkCompareOp.VK_COMPARE_OP_ALWAYS, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		skyPipeline = renderPass.createGraphicsPipeline(skyVertStage, skyFragStage, noVertices, inputAssembly, viewportInfo, rasterization, multisample, blend, noDepth, skyLayout);
	}

	// what every pixel sees, for the path tracer
	private void createGbufferPass() {
		VkAttachmentDescription[7] attachments;
		VkAttachmentReference[6] colors;
		foreach (uint i; 0 .. 7) {
			bool depth = i == 6;
			attachments[i] = VkAttachmentDescription(
				0,
				depth ? VkFormat.VK_FORMAT_D32_SFLOAT : targetFormat(gbufferTarget(i, 0)),
				VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT,
				VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR,
				depth ? VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE : VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE,
				VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE,
				VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE,
				VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED,
				depth ? VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL : VkImageLayout.VK_IMAGE_LAYOUT_GENERAL
			);
			if (!depth) colors[i] = VkAttachmentReference(i, VkImageLayout.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
		}
		auto depthRef = VkAttachmentReference(6, VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
		gbufferPass = device.createRenderPass(attachments[], array(subpassDescription([], colors[], [], &depthRef, [])), []);
	}

	private static int gbufferTarget(uint attachment, uint now) {
		static immutable int[6] order = [Target.normal0, Target.distance0, Target.albedo, Target.bumped, Target.motion, Target.water];
		return order[attachment] + (attachment < 2 ? now : 0);
	}

	private void createGbuffer() {
		foreach (uint now; 0 .. 2) {
			VkImageView[7] views;
			foreach (uint i; 0 .. 6) views[i] = targets[gbufferTarget(i, now)].view.imageView;
			views[6] = depthView.imageView;
			gbufferFramebuffers[now] = gbufferPass.createFramebuffer(views[], renderExtent.width, renderExtent.height, 1);
		}
		auto vertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, gbufferVertShader, "main", [], 0, null);
		auto fragStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, gbufferFragShader, "main", [], 0, null);
		auto waterStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, gbufferWaterShader, "main", [], 0, null);
		auto vertexInput = vertexInputState(vertexBindings[], vertexAttributes[]);
		auto inputAssembly = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, false);
		VkViewport[1] viewport = [VkViewport(0.0f, 0.0f, renderExtent.width, renderExtent.height, 0.0f, 1.0f)];
		VkRect2D[1] scissor = [VkRect2D(VkOffset2D(0, 0), renderExtent)];
		auto viewportInfo = viewportState(viewport[], scissor[]);
		auto rasterization = rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, VkCullModeFlagBits.VK_CULL_MODE_NONE, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, false, 0, 0, 0, 1);
		auto multisample = multisampleState(VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, false, 0, [], false, false);
		auto depthStencil = depthStencilState(true, true, VkCompareOp.VK_COMPARE_OP_LESS, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		// the water is drawn afterwards and only leaves its distance, what is behind it stays
		VkPipelineColorBlendAttachmentState[6] all, water;
		foreach (i; 0 .. 6) {
			all[i].blendEnable = water[i].blendEnable = VK_FALSE;
			all[i].colorWriteMask = 0xf;
			water[i].colorWriteMask = i == 5 ? 0xf : 0;
		}
		auto blend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, all[], [0.0, 0.0, 0.0, 0.0]);
		gbufferPipeline = gbufferPass.createGraphicsPipeline(vertStage, fragStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, blend, depthStencil, gbufferLayout);
		auto waterBlend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, water[], [0.0, 0.0, 0.0, 0.0]);
		gbufferWaterPipeline = gbufferPass.createGraphicsPipeline(vertStage, waterStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, waterBlend, depthStencil, gbufferLayout);
	}

	private void createHudPipeline() {
		auto vertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, hudVertShader, "main", [], 0, null);
		auto fragStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, hudFragShader, "main", [], 0, null);
		auto vertexInput = vertexInputState(
			array(VkVertexInputBindingDescription(0, HudVertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX)),
			array(
				VkVertexInputAttributeDescription(0, 0, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 0),
				VkVertexInputAttributeDescription(1, 0, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, float.sizeof * 4)
			)
		);
		auto inputAssembly = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, false);
		auto viewport = VkViewport(0.0f, 0.0f, extent.width, extent.height, 0.0f, 1.0f);
		auto scissor = VkRect2D(VkOffset2D(0, 0), extent);
		auto viewportInfo = viewportState(array(viewport), array(scissor));
		auto rasterization = rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, VkCullModeFlagBits.VK_CULL_MODE_NONE, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, false, 0, 0, 0, 1);
		auto multisample = multisampleState(VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, false, 0, [], false, false);
		VkPipelineColorBlendAttachmentState blendAttachment;
		blendAttachment.blendEnable = VK_TRUE;
		blendAttachment.colorWriteMask = 0xf;
		blendAttachment.srcColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_SRC_ALPHA;
		blendAttachment.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
		blendAttachment.colorBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		blendAttachment.srcAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		blendAttachment.dstAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		blendAttachment.alphaBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		auto blend = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(blendAttachment), [0.0, 0.0, 0.0, 0.0]);
		auto depthStencil = depthStencilState(false, false, VkCompareOp.VK_COMPARE_OP_ALWAYS, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		hudPipeline = hudRenderPass.createGraphicsPipeline(vertStage, fragStage, vertexInput, inputAssembly, viewportInfo, rasterization, multisample, blend, depthStencil, hudLayout);
	}

	// ---- drawing ----

	// Waits until the gpu has finished the frame that used the same memory as the next one
	void waitForGpu() {
		finish(*slot, true);
	}

	private void finish(ref FrameSlot s, bool freeGarbage) {
		if (!s.busy) return;
		s.busy = false;
		s.fence.wait();
		s.fence.reset();
		readTimes(s);
		saveCapture(s);
		foreach (m; s.built.items[0 .. s.built.count]) m.scratch.destroy();
		s.built.clear();
		if (freeGarbage) sweep(s);
	}

	private void sweep(ref FrameSlot s) {
		foreach (m; s.garbage.items[0 .. s.garbage.count]) freeMesh(m);
		s.garbage.clear();
	}

	private void finishAll() {
		foreach (ref s; slots) finish(s, false);
		foreach (ref s; slots) sweep(s);
	}

	// Waits until there is an image to draw into. False: not yet, or needsResize is set
	bool acquire() {
		if (haveImage) return true;
		if (needsResize) return false;
		enum ulong patience = 100_000_000; // nanoseconds. A hidden window may never get an image
		imageIndex = swapchain.aquireNextImage(patience, slot.imageReady.semaphore, null);
		VkResult result = swapchain.result.result;
		if (result != VkResult.VK_SUCCESS && result != VkResult.VK_SUBOPTIMAL_KHR) {
			// (nothing will signal the semaphore in this case)
			if (result != VkResult.VK_TIMEOUT && result != VkResult.VK_NOT_READY) needsResize = true;
			return false;
		}
		haveImage = true;
		return true;
	}

	// Records everything that the gpu has to do for a frame. False: there is no image to draw into
	bool prepare(ref Frame f) {
		bool resized = f.width != requestedWidth || f.height != requestedHeight || needsResize || f.settings.scale != settings.scale;
		bool changed = resized || !sameSettings(f.settings, settings);
		settings = f.settings;
		if (!rtSupported) settings.pathTracing = false;
		if (changed || f.resetHistory) discardHistory = true;
		if (resized) {
			requestedWidth = f.width;
			requestedHeight = f.height;
			resize(f.width, f.height);
		}
		if (!acquire()) return false;
		useTextures(settings.textures);
		createOptional();
		setVertices(slot.creatures, f.creatures.slice());
		setVertices(slot.held, f.held.slice());
		setHud(f.hud.slice());
		draws = triangles = 0;
		slot.measured = false;

		bool pathTracing = settings.pathTracing;
		bool resetHistory = discardHistory || !havePrevCamera;
		discardHistory = false;
		if (!havePrevCamera) prevCamera = f.camera;
		prepareReference(f, resetHistory);
		if (pathTracing && !rtReady) resetHistory = true;
		prepareMoving(f, resetHistory);
		float[2] jitter = 0;
		debugging = pathTracing && settings.reference.samples == 0 && settings.debugView != debugOff && settings.debugView < debugViewCount;
		// (without the jitter every pixel of the views is one of the image)
		if (settings.antiAliasing && !debugging && !(pathTracing && settings.reference.samples > 0)) {
			jitter[0] = halton(frameNumber % 16 + 1, 2) - 0.5f;
			jitter[1] = halton(frameNumber % 16 + 1, 3) - 0.5f;
		}
		writeParams(f, resetHistory, jitter);

		cmdBuffer = &slot.scene;
		cmdBuffer.begin();
		if (canMeasure) cmdBuffer.resetQueryPool(slot.queries, 0, GpuPass.count * 2);
		// everything that the last frame has written
		enum all = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		cmdBuffer.pipelineBarrier(all, all, 0, array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_MEMORY_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_MEMORY_READ_BIT | VkAccessFlagBits.VK_ACCESS_MEMORY_WRITE_BIT)), [], []);
		auto colorRange = VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1);
		foreach (i; 0 .. cast(int) Target.count) {
			if (!targets[i].needsInit) continue;
			targets[i].needsInit = false;
			cmdBuffer.pipelineBarrier(
				VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
				0, [], [],
				array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, targets[i].image.image, colorRange))
			);
		}
		if (pathTracing) {
			recordPathTracing(f);
		} else {
			writeRasterSet();
			recordShadows(f);
			recordRaster(f, cast(float) extent.width / extent.height, jitter[0], jitter[1]);
		}
		if (f.capture[0] != 0) recordCapture(f.capture);
		else if (referenceFinished()) {
			referenceSaved = true;
			recordCapture(settings.reference.file);
		}
		cmdBuffer.end();

		cmdBuffer = &slot.output;
		cmdBuffer.begin();
		beginPass(GpuPass.antialiasing);
		recordTaa(imageIndex);
		endPass(GpuPass.antialiasing);
		beginPass(GpuPass.hud);
		recordHud(imageIndex);
		endPass(GpuPass.hud);
		cmdBuffer.end();
		prevCamera = f.camera;
		havePrevCamera = true;
		rtReady = pathTracing;
		wasDebugging = debugging;
		lastJitter = jitter;
		return true;
	}
	private bool rtReady; // the last frame was path traced
	private bool debugging, wasDebugging; // this and the last frame show what is in the images of the path tracer

	private static bool sameSettings(ref const RenderSettings a, ref const RenderSettings b) {
		return a.pathTracing == b.pathTracing && a.features == b.features && a.antiAliasing == b.antiAliasing && a.textures == b.textures && a.scale == b.scale
			&& a.reference.samples == b.reference.samples && a.reference.bounces == b.reference.bounces && a.reference.byChance == b.reference.byChance;
	}

	private void writeParams(ref Frame f, bool resetHistory, float[2] jitter) {
		FrameParams params;
		float aspect = cast(float) extent.width / cast(float) extent.height;
		setCamera(params.pos, params.forward, params.right, params.up, f.camera, aspect);
		setCamera(params.prevPos, params.prevForward, params.prevRight, params.prevUp, prevCamera, aspect);
		params.sun = [f.sun.x, f.sun.y, f.sun.z, f.time]; // (time: twinkling of the stars)
		params.misc = [frameNumber, settings.reference.bounces, renderExtent.width, renderExtent.height];
		params.settings = [resetHistory ? 1 : 0, maxHistory, textureBlocks[settings.textures], settings.features];
		if (settings.reference.samples > 0) params.settings[3] |= PathFeature.lamps;
		params.target = [extent.width, extent.height, resetHistory || !settings.antiAliasing ? 1 : 0, settings.pathTracing ? 1 : 0];
		// the debug views are finished colors, and must not be mixed with other pictures
		if (debugging) params.target[3] = 0;
		if (debugging || wasDebugging) params.target[2] = 1;
		if (resetHistory) lastJitter = jitter;
		params.jitter = [jitter[0], jitter[1], lastJitter[0], lastJitter[1]];
		params.limits[0] = f.fogEnd + 28; // nothing is further away than that
		params.viewProj = viewProjection(f.camera, aspect, nearPlane, farPlane, jitter[0], jitter[1], renderExtent.width, renderExtent.height);
		params.viewProjNow = viewProjection(f.camera, aspect, nearPlane, farPlane);
		params.viewProjBefore = resetHistory ? params.viewProjNow : lastViewProj;
		lastViewProj = params.viewProjNow;
		if (settings.pathTracing) {
			grid.update(f.camera.pos);
			params.grid = [grid.firstX, 0, grid.firstZ, 0];
			writeChanges(params, f.sun, resetHistory);
		}
		writeBuffer(slot.frameBuffer, &params, FrameParams.sizeof);
	}
	private enum uint maxHistory = 64; // frames in the average

	// where the radiance cache has to forget what it knows
	private void writeChanges(ref FrameParams params, Vec3 sun, bool resetHistory) {
		// 1.8 degrees. Within a single frame only if the time was changed. Otherwise that takes about 6 seconds, and then
		// the old light counts half as much: cells that are seldom hit would keep that of an earlier hour
		enum float sunStep = 0.9995f;
		params.limits[2] = 1;
		if (resetHistory || dot(sun, lastSun) < sunStep) {
			everythingChanged = true;
			fadeSun = sun;
		} else if (dot(sun, fadeSun) < sunStep) {
			params.limits[2] = 0.5f;
			fadeSun = sun;
		}
		lastSun = sun;
		params.changes = 0;
		if (everythingChanged) {
			params.changes[0] = GpuChange.valid | GpuChange.everything;
		} else {
			foreach (i; 0 .. changeCount) params.changes[i] = changes[i] | (grid.lightsChanged ? GpuChange.wide : 0);
		}
		grid.lightsChanged = false;
		everythingChanged = false;
		meshesChanged = false;
		changeCount = 0;
	}

	// the slow and exact picture is collected as long as nothing moves
	private void prepareReference(ref Frame f, bool resetHistory) {
		reference = settings.reference;
		if (!settings.pathTracing || reference.samples == 0) return;
		if (resetHistory || f.camera != prevCamera || meshesChanged) {
			referenceSamples = 0;
			referenceSaved = false;
		}
	}
	private bool referenceFinished() {
		return settings.pathTracing && reference.samples > 0 && referenceSamples >= reference.samples && !referenceSaved && reference.file[0] != 0;
	}

	// The things that move: where they are now and where they were. instances[0] is for everything that does not move,
	// instances[1] for what has its own vertices in every frame, then the models follow
	private enum uint movingInstance = 1, firstModel = 2;
	private void prepareMoving(ref Frame f, bool resetHistory) {
		instances.clear();
		InstanceData d;
		instances.add(d);
		d.flags = 1;
		instances.add(d);
		size_t hint = 0;
		foreach (ref m; f.models.slice()) {
			if (instances.count == maxInstances) break;
			d.now = d.before = m.place;
			d.light = m.light;
			d.flags = m.hurt ? 3 : 1;
			if (!resetHistory) {
				foreach (k; 0 .. lastModels.count) {
					const(Model)* old = &lastModels.items[(hint + k) % lastModels.count];
					if (old.id != m.id) continue;
					d.before = old.place;
					hint += k + 1;
					break;
				}
			}
			instances.add(d);
		}
		writeBuffer(slot.instances, instances.items.ptr, instances.count * InstanceData.sizeof);
		if (!settings.pathTracing) return;

		const(Vertex)[] now = f.creatures.slice();
		vertexWork.set(now);
		hint = 0;
		if (!resetHistory) {
			foreach (ref r; f.ranges.slice()) {
				foreach (k; 0 .. lastRanges.count) {
					const(MovingRange)* old = &lastRanges.items[(hint + k) % lastRanges.count];
					if (old.id != r.id) continue;
					hint += k + 1;
					if (old.count == r.count) memcpy(vertexWork.items.ptr + r.first, lastCreatures.items.ptr + old.first, r.count * Vertex.sizeof);
					break;
				}
			}
		}
		writeBuffer(slot.creaturesBefore, vertexWork.items.ptr, slot.creatures.vertexCount * Vertex.sizeof);

		now = f.held.slice();
		bool same = !resetHistory && lastHeld.count == now.length;
		vertexWork.set(same ? lastHeld.slice() : now);
		if (!same) {
			// something else than before: as if it had been in the same place in front of the camera
			foreach (ref v; vertexWork.items[0 .. vertexWork.count]) {
				Vec3 p = sub(Vec3(v.x, v.y, v.z), f.camera.pos);
				Vec3 q = add(prevCamera.pos, add(add(mul(prevCamera.right, dot(p, f.camera.right)), mul(prevCamera.up, dot(p, f.camera.up))), mul(prevCamera.forward, dot(p, f.camera.forward))));
				v.x = q.x;
				v.y = q.y;
				v.z = q.z;
			}
		}
		writeBuffer(slot.heldBefore, vertexWork.items.ptr, slot.held.vertexCount * Vertex.sizeof);
		lastCreatures.set(f.creatures.slice());
		lastRanges.set(f.ranges.slice());
		lastModels.set(f.models.slice());
		lastHeld.set(now);
	}

	// Hands the frame to the gpu. waitForGpu waits until it is finished
	void submit() {
		queue.submit(array(slot.scene.commandBuffer), [], [], 0, null);
		queue.submit(array(slot.output.commandBuffer), array(slot.imageReady.semaphore), array(renderDone[imageIndex].semaphore),
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, slot.fence.fence);
		slot.busy = true;
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) slot.built.add(pending[i]);
			pending[i] = null;
		}
		pendingCount = 0;
		frameNumber++;
		slot = &slots[frameNumber % framesInFlight];
	}

	void present() {
		haveImage = false;
		if (queue.present(array(renderDone[imageIndex].semaphore), array(swapchain.swapchain), array(imageIndex)) != VkResult.VK_SUCCESS) needsResize = true;
	}

	// ---- saving pictures ----

	// copies the scene to where the processor can read it
	private void recordCapture(ref const char[200] file) {
		slot.captureFile = file;
		slot.captureWidth = renderExtent.width;
		slot.captureHeight = renderExtent.height;
		createBuffer(slot.capture, cast(size_t) renderExtent.width * renderExtent.height * 8, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_DST_BIT, false, 16);
		enum all = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		cmdBuffer.pipelineBarrier(all, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_MEMORY_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT)), [], []);
		cmdBuffer.copyImageToBuffer(targets[Target.sceneColor].image, slot.capture, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, 0, 0, 0,
			VkImageSubresourceLayers(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1), VkOffset3D(0, 0, 0), VkExtent3D(renderExtent.width, renderExtent.height, 1));
		cmdBuffer.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, all | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_HOST_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_HOST_READ_BIT)), [], []);
	}

	// when the frame is finished
	private void saveCapture(ref FrameSlot s) {
		if (s.captureFile[0] == 0) return;
		Memory* memory = &cast(Memory) s.capture.allocatedMemory.allocatorList.memory;
		void* p = memory.map(s.capture.allocatedMemory.allocation.offset, cast(size_t) s.captureWidth * s.captureHeight * 8);
		bool ok = writePfm(s.captureFile.ptr, cast(const(ushort)*) p, s.captureWidth, s.captureHeight);
		memory.unmap();
		s.capture.destroy();
		writeln(ok ? "saved " : "cannot write ", s.captureFile[0 .. strlen(s.captureFile.ptr)]);
		s.captureFile = 0;
	}

	// ---- measuring ----

	// the time between the two is measured. Every pass at most once per frame
	private void beginPass(GpuPass pass) {
		if (!canMeasure) return;
		slot.measured[pass] = true;
		cmdBuffer.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, slot.queries, pass * 2);
	}
	private void endPass(GpuPass pass) {
		if (canMeasure) cmdBuffer.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, slot.queries, pass * 2 + 1);
	}

	private void readTimes(ref FrameSlot slot) {
		perf.gpu = 0;
		perf.gpuTotal = 0;
		if (!canMeasure) return;
		double toMs = instance.physicalDevices[0].properties.limits.timestampPeriod * 1e-6;
		ulong first = 0, last = 0;
		foreach (i; 0 .. cast(int) GpuPass.count) {
			if (!slot.measured[i]) continue;
			ulong[2] t;
			// the frame is finished, so they are there
			if (slot.queries.getResults(i * 2, 2, t.sizeof, t.ptr, ulong.sizeof, VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT) != VkResult.VK_SUCCESS) continue;
			if (first == 0) first = t[0];
			last = t[1];
			perf.gpu[i] = cast(float) (((t[1] - t[0]) & timestampMask) * toMs);
		}
		perf.gpuTotal = cast(float) (((last - first) & timestampMask) * toMs);
	}

	// what is known about the last frame. (The times of the gpu are those of the last one that is finished)
	void measured(ref FramePerf p) {
		p = perf;
		p.gpuMeasured = canMeasure;
		p.pathTracing = settings.pathTracing;
		p.width = renderExtent.width;
		p.height = renderExtent.height;
		p.draws = draws;
		p.triangles = triangles;
		p.meshes = meshCount;
		p.hudTriangles = hudVertexCount / 3;
		p.meshMegabytes = cast(float) (meshBytes / (1024 * 1024));
	}

	private static void setCamera(ref float[4] pos, ref float[4] forward, ref float[4] right, ref float[4] up, ref Camera c, float aspect) {
		pos[0] = c.pos.x; pos[1] = c.pos.y; pos[2] = c.pos.z;
		forward[0] = c.forward.x; forward[1] = c.forward.y; forward[2] = c.forward.z;
		forward[3] = tanf(c.fov * 0.5f);
		right[0] = c.right.x; right[1] = c.right.y; right[2] = c.right.z;
		right[3] = aspect;
		up[0] = c.up.x; up[1] = c.up.y; up[2] = c.up.z;
	}

	private void colorBarrier(uint imageIndex, VkPipelineStageFlags srcStage, VkPipelineStageFlags dstStage, VkAccessFlags srcAccess, VkAccessFlags dstAccess, VkImageLayout from, VkImageLayout to) {
		cmdBuffer.pipelineBarrier(srcStage, dstStage, 0, [], [], array(
			imageMemoryBarrier(srcAccess, dstAccess, from, to, swapchain.images[imageIndex], VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1))
		));
	}

	// anti aliasing / upscaling: scene image -> swapchain image
	private void recordTaa(uint imageIndex) {
		uint now = frameNumber & 1;
		SetWriter w;
		w.image(0, 0, targets[Target.sceneColor].view);
		w.image(1, 0, targets[settings.pathTracing ? Target.distance0 + now : Target.sceneDepth].view);
		w.image(2, 0, targets[Target.taa0 + now].view);
		w.image(3, 0, swapchainViews[imageIndex]);
		w.uniform(4, slot.frameBuffer.buffer);
		w.sampled(5, historySampler.sampler, targets[Target.taa1 - now].view, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL);
		w.image(6, 0, targets[Target.motion].view);
		w.finish(device.device, slot.taaSet);
		colorBarrier(imageIndex,
			// (the same stage that waits for the image)
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
			0, VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT,
			VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL);
		cmdBuffer.bindPipeline(taaPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE);
		cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE, taaLayout, 0, array(slot.taaSet), []);
		cmdBuffer.dispatch((extent.width + 7) / 8, (extent.height + 7) / 8, 1);
		// the image stays in the general layout, recordHud transitions it for presentation
	}

	private void recordHud(uint imageIndex) {
		float[2] screenSize;
		screenSize[0] = extent.width;
		screenSize[1] = extent.height;
		VkClearValue unused; // the attachment is loaded, not cleared
		cmdBuffer.beginRenderPass(hudRenderPass, hudFramebuffers[imageIndex], VkRect2D(VkOffset2D(0, 0), extent),
			array(unused), VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		if (hudVertexCount > 0) {
			cmdBuffer.bindPipeline(hudPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
			cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS, hudLayout, 0, array(hudSet), []);
			cmdBuffer.pushConstants(hudLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, screenSize.sizeof, screenSize.ptr);
			cmdBuffer.bindVertexBuffers(0, array(slot.hudVertices.buffer), array(cast(ulong) 0));
			cmdBuffer.draw(hudVertexCount, 1, 0, 0);
		}
		cmdBuffer.endRenderPass();
	}

	// depth as seen from the sun, or from the moon at night
	private void recordShadows(ref Frame f) {
		Vec3 sun = f.sun;
		Vec3 toLight = sun.y >= 0 ? sun : mul(sun, -1);
		ShadowParams params;
		params.lightViewProj = shadowMatrix(toLight, f.camera.pos, shadowRadius, 160.0f, shadowMapSize);
		writeBuffer(slot.shadowParams, &params, ShadowParams.sizeof);

		VkClearValue depthClear;
		depthClear.depthStencil = VkClearDepthStencilValue(1.0f, 0);
		beginPass(GpuPass.shadow);
		cmdBuffer.beginRenderPass(shadowRenderPass, shadowFramebuffer, VkRect2D(VkOffset2D(0, 0), VkExtent2D(shadowMapSize, shadowMapSize)),
			array(depthClear), VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		cmdBuffer.bindPipeline(shadowPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		cmdBuffer.pushConstants(shadowLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 16, params.lightViewProj.ptr);
		foreach (h; f.around.slice()) drawMesh(find(h));
		drawMoving(f);
		cmdBuffer.endRenderPass();
		endPass(GpuPass.shadow);
	}

	private void recordRaster(ref Frame f, float aspect, float jitterX, float jitterY) {
		Camera camera = f.camera;
		Vec3 sun = f.sun;
		float time = f.time;
		RasterPush push;
		push.viewProj = viewProjection(camera, aspect, nearPlane, farPlane, jitterX, jitterY, renderExtent.width, renderExtent.height);
		push.camPos[0] = camera.pos.x;
		push.camPos[1] = camera.pos.y;
		push.camPos[2] = camera.pos.z;
		push.camPos[3] = time; // waves
		push.sun[0] = sun.x;
		push.sun[1] = sun.y;
		push.sun[2] = sun.z;
		push.sun[3] = f.fogEnd;
		push.settings[0] = textureBlocks[settings.textures];

		VkClearValue depthClear;
		depthClear.depthStencil = VkClearDepthStencilValue(1.0f, 0);
		beginPass(GpuPass.opaque);
		cmdBuffer.beginRenderPass(renderPass, sceneFramebuffer, VkRect2D(VkOffset2D(0, 0), renderExtent),
			array(VkClearValue(VkClearColorValue([0.0f, 0.0f, 0.0f, 1.0f])), // the sky draws over it
			 VkClearValue(VkClearColorValue([1e6f, 0.0f, 0.0f, 0.0f])), depthClear), VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		SkyPush sky;
		sky.forward = [camera.forward.x, camera.forward.y, camera.forward.z, tanf(camera.fov * 0.5f)];
		sky.right = [camera.right.x, camera.right.y, camera.right.z, aspect];
		sky.up = [camera.up.x, camera.up.y, camera.up.z, time];
		sky.sun = [sun.x, sun.y, sun.z, 0.0f];
		cmdBuffer.bindPipeline(skyPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		cmdBuffer.pushConstants(skyLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, SkyPush.sizeof, &sky);
		cmdBuffer.draw(3, 1, 0, 0);

		cmdBuffer.bindPipeline(rasterPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		cmdBuffer.pushConstants(rasterLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, RasterPush.sizeof, &push);
		cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS, rasterLayout, 0, array(slot.rasterSet), []);
		foreach (h; f.opaque.slice()) drawMesh(find(h));
		drawMoving(f);
		drawMesh(slot.held, movingInstance);
		endPass(GpuPass.opaque);
		beginPass(GpuPass.water);
		cmdBuffer.bindPipeline(waterAbsorbPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		foreach (h; f.water.slice()) drawMesh(find(h));
		cmdBuffer.bindPipeline(waterPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		foreach (h; f.water.slice()) drawMesh(find(h));
		cmdBuffer.endRenderPass();
		endPass(GpuPass.water);
		// the anti aliasing pass reads the attachments
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
			0, array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT)), [], []
		);
	}

	private void writeRasterSet() {
		enum readOnly = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		SetWriter w;
		w.uniform(0, slot.shadowParams.buffer);
		w.sampled(1, shadowSampler.sampler, shadowView, VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL);
		w.sampled(2, textureSampler.sampler, textures[settings.textures][0].view, readOnly);
		w.sampled(3, textureSampler.sampler, textures[settings.textures][1].view, readOnly);
		w.finish(device.device, slot.rasterSet);
	}

	// before: its vertices in the last frame if they are others
	private void drawMesh(GpuMesh* m, uint instance = 0, VkBuffer before = null) {
		if (m is null || m.vertexCount == 0) return;
		VkBuffer[3] buffers = [m.vertexBuffer.buffer, slot.instances.buffer, before != null ? before : m.vertexBuffer.buffer];
		VkDeviceSize[3] offsets = 0;
		cmdBuffer.bindVertexBuffers(0, buffers[], offsets[]);
		cmdBuffer.draw(m.vertexCount, 1, 0, instance);
		draws++;
		triangles += m.vertexCount / 3;
	}

	// everything but the world and what the player holds
	private void drawMoving(ref Frame f) {
		drawMesh(slot.creatures, movingInstance, slot.creaturesBefore.buffer);
		foreach (i, ref m; f.models.slice()) {
			if (firstModel + i < instances.count) drawMesh(find(m.mesh), cast(uint) (firstModel + i));
		}
	}

	private void recordPathTracing(ref Frame f) {
		uploadLights();
		beginPass(GpuPass.acceleration);
		buildStructures(f);
		endPass(GpuPass.acceleration);
		uint now = frameNumber & 1;
		writeTraceSets(now);
		beginPass(GpuPass.gbuffer);
		recordGbuffer(f, now);
		endPass(GpuPass.gbuffer);

		enum compute = VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE;
		cmdBuffer.bindDescriptorSets(compute, traceLayout, 0, array(slot.traceSet), []);
		void pass(TracePass which, uint groupsX, uint groupsY, uint a = 0, uint b = 0, uint c = 0, uint d = 0) {
			PassPush push;
			push.pass = [a, b, c, d];
			cmdBuffer.bindPipeline(tracePipelines[which], compute);
			cmdBuffer.pushConstants(traceLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT, 0, PassPush.sizeof, &push);
			cmdBuffer.dispatch(groupsX, groupsY, 1);
			// the next pass reads what this one wrote
			cmdBuffer.pipelineBarrier(
				VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
				0, array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT)), [], []
			);
		}
		// groups of 8 x 8 for a part of the image
		uint width = renderExtent.width, height = renderExtent.height;
		static uint groups(uint size, uint part) { return ((size + part - 1) / part + 7) / 8; }
		uint x = groups(width, 1), y = groups(height, 1);

		if (reference.samples > 0) {
			beginPass(GpuPass.direct);
			pass(TracePass.direct, x, y);
			endPass(GpuPass.direct);
			beginPass(GpuPass.indirect);
			if (referenceSamples < reference.samples) {
				uint n = reference.samples - referenceSamples;
				if (n > 4) n = 4;
				pass(TracePass.reference, x, y, referenceSamples, n, reference.byChance ? 1 : 0);
				referenceSamples += n;
			}
			endPass(GpuPass.indirect);
			beginPass(GpuPass.composite);
			pass(TracePass.composite, x, y, 0, 0, 1);
			endPass(GpuPass.composite);
			return;
		}

		// the debug views that belong to this place
		void show(DebugStage stage) {
			if (!debugging) return;
			bool overview = settings.debugView == debugOverview;
			uint columns = overview ? overviewColumns : 1;
			foreach (uint i; 0 .. columns * columns) {
				const(DebugView)* view = &debugViews[overview ? overviewViews[i] : settings.debugView - firstDebugView];
				if (view.stage != stage) continue;
				// (the parts are not all of the same size if the image cannot be divided)
				pass(TracePass.debugView, (width / columns + 8) / 8, (height / columns + 8) / 8, view.image, view.parameter,
					i % columns | i / columns << 8 | columns << 16, *cast(const(uint)*) &settings.debugBrightness);
			}
		}

		show(DebugStage.gbuffer);
		if (settings.features & PathFeature.cache) {
			beginPass(GpuPass.cache);
			pass(TracePass.cacheUpdate, groups(width, 5), groups(height, 5));
			pass(TracePass.cacheResolve, cacheEntries / 64, 1);
			endPass(GpuPass.cache);
		}
		show(DebugStage.cache);
		beginPass(GpuPass.direct);
		pass(TracePass.direct, x, y);
		endPass(GpuPass.direct);
		show(DebugStage.direct);
		beginPass(GpuPass.indirect);
		pass(TracePass.indirect, x, y);
		endPass(GpuPass.indirect);
		show(DebugStage.indirect);
		if (settings.features & PathFeature.gradients) {
			beginPass(GpuPass.gradient);
			pass(TracePass.gradient, groups(width, 3), groups(height, 3));
			show(DebugStage.gradient);
			foreach (i; 0 .. 2) pass(TracePass.gradientFilter, groups(width, 3), groups(height, 3), i);
			endPass(GpuPass.gradient);
		} else {
			show(DebugStage.gradient);
		}
		show(DebugStage.gradientFilter);
		beginPass(GpuPass.temporal);
		pass(TracePass.temporal, x, y); // accumulates the frames
		endPass(GpuPass.temporal);
		show(DebugStage.temporal);
		beginPass(GpuPass.filter);
		static assert(directIterations == 5 && indirectIterations == 5, "debug_view.d has a stage for each");
		foreach (i; 0 .. indirectIterations) {
			pass(TracePass.atrous, x, y, i, i < directIterations ? 1 : 0);
			show(cast(DebugStage) (DebugStage.filter1 + i));
		}
		endPass(GpuPass.filter);
		if (debugging) return; // (the picture would overwrite the view)
		beginPass(GpuPass.composite);
		pass(TracePass.composite, x, y, directIterations & 1, indirectIterations & 1); // the final images have these numbers
		endPass(GpuPass.composite);
	}

	private void uploadLights() {
		if (!grid.changed) return;
		grid.changed = false;
		enum size_t lightBytes = maxLights * Light.sizeof, cellBytes = cellElements * uint.sizeof;
		Memory* memory = &cast(Memory) slot.lightUpload.allocatedMemory.allocatorList.memory;
		void* p = memory.map(slot.lightUpload.allocatedMemory.allocation.offset, lightBytes + cellBytes);
		memcpy(p, grid.lights.ptr, lightBytes);
		memcpy(p + lightBytes, grid.cells.ptr, cellBytes);
		memory.unmap();
		cmdBuffer.copyBuffer(slot.lightUpload, 0, lightBuffer, 0, lightBytes);
		cmdBuffer.copyBuffer(slot.lightUpload, lightBytes, cellBuffer, 0, cellBytes);
		cmdBuffer.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT)), [], []);
	}

	// Everything that rays can hit: the world around the camera and what moves in it, but no water and not what the
	// player holds
	private void buildStructures(ref Frame f) {
		uint count = 0;
		auto places = cast(VkAccelerationStructureInstanceKHR*) malloc(maxInstances * VkAccelerationStructureInstanceKHR.sizeof);
		auto addresses = cast(ulong*) malloc(maxInstances * ulong.sizeof);
		scope (exit) {
			free(places);
			free(addresses);
		}
		void addInstance(GpuMesh* m, ref const float[4][3] place, bool moves) {
			if (m is null || m.vertexCount == 0 || count >= maxInstances) return;
			ensureBlas(m);
			VkAccelerationStructureInstanceKHR i;
			memset(&i, 0, i.sizeof);
			memcpy(&i.transform.matrix, &place, place.sizeof);
			i.instanceCustomIndex = count | (moves ? 0x800000 : 0); // see trace.glsl
			i.mask = 0xff;
			i.flags = cast(VkGeometryInstanceFlagsKHR) VkGeometryInstanceFlagBitsKHR.VK_GEOMETRY_INSTANCE_TRIANGLE_FACING_CULL_DISABLE_BIT_KHR;
			i.accelerationStructureReference = m.blasAddress;
			places[count] = i;
			addresses[count] = m.vertexBuffer.getDeviceAddress();
			count++;
		}
		InstanceData still;
		foreach (h; f.around.slice()) addInstance(find(h), still.now, false);
		addInstance(slot.creatures, still.now, true);
		foreach (ref m; f.models.slice()) addInstance(find(m.mesh), m.place, true);
		writeBuffer(slot.tlasInstances, places, count * VkAccelerationStructureInstanceKHR.sizeof);
		writeBuffer(slot.meshTable, addresses, count * ulong.sizeof);

		// new meshes
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) buildBlas(pending[i]);
		}
		if (slot.creatures.vertexCount > 0) buildBlas(slot.creatures);
		enum build = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ACCELERATION_STRUCTURE_BUILD_BIT_KHR;
		auto written = memoryBarrier(VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_WRITE_BIT_KHR, VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_READ_BIT_KHR);
		cmdBuffer.pipelineBarrier(build, build, 0, array(written), [], []);
		tlas.build(slot.tlasInstances.getDeviceAddress(), count, *cmdBuffer);
		cmdBuffer.pipelineBarrier(build, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, array(written), [], []);
	}

	private void writeTraceSets(uint now) {
		enum readOnly = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		SetWriter w;
		VkWriteDescriptorSetAccelerationStructureKHR structure = writeAccelerationStructure(tlas.tlas);
		w.accelerationStructure(0, &structure);
		w.storage(1, slot.meshTable.buffer);
		// element 0 belongs to this frame, 1 to the last one
		void both(uint binding, int first) {
			w.image(binding, 0, targets[first + now].view);
			w.image(binding, 1, targets[first + 1 - now].view);
		}
		both(2, Target.normal0);
		both(3, Target.distance0);
		w.image(4, 0, targets[Target.albedo].view);
		w.image(5, 0, targets[Target.bumped].view);
		w.image(6, 0, targets[Target.motion].view);
		w.image(7, 0, targets[Target.water].view);
		w.image(8, 0, targets[Target.added].view);
		w.uniform(9, slot.frameBuffer.buffer);
		both(10, Target.noisyDirect0);
		w.sampled(11, textureSampler.sampler, textures[settings.textures][0].view, readOnly);
		w.sampled(12, textureSampler.sampler, textures[settings.textures][1].view, readOnly);
		both(13, Target.noisyIndirect0);
		both(14, Target.historyDirect0);
		both(15, Target.historyIndirect0);
		both(16, Target.moments0);
		both(17, Target.filteredDirect0);
		both(18, Target.filteredIndirect0);
		both(19, Target.gradient0);
		w.image(20, 0, targets[Target.sceneColor].view);
		w.storage(21, lightBuffer.buffer);
		w.storage(22, cellBuffer.buffer);
		w.storage(23, cacheBuffer.buffer);
		w.storage(24, noiseBuffer.buffer);
		w.image(25, 0, targets[Target.reference].view);
		w.storage(26, reservoirs[now].buffer);
		w.storage(27, reservoirs[1 - now].buffer);
		w.finish(device.device, slot.traceSet);

		w.uniform(0, slot.frameBuffer.buffer);
		w.sampled(1, textureSampler.sampler, textures[settings.textures][0].view, readOnly);
		w.sampled(2, textureSampler.sampler, textures[settings.textures][1].view, readOnly);
		w.finish(device.device, slot.gbufferSet);
	}

	private void recordGbuffer(ref Frame f, uint now) {
		VkClearValue[7] clear;
		foreach (i; 0 .. 6) clear[i] = VkClearValue(VkClearColorValue([i == 1 ? -1e6f : 0.0f, 0.0f, 0.0f, 0.0f])); // (very far away: the sky)
		clear[6].depthStencil = VkClearDepthStencilValue(1.0f, 0);
		enum graphics = VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS;
		cmdBuffer.beginRenderPass(gbufferPass, gbufferFramebuffers[now], VkRect2D(VkOffset2D(0, 0), renderExtent), clear[], VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		cmdBuffer.bindPipeline(gbufferPipeline, graphics);
		cmdBuffer.bindDescriptorSets(graphics, gbufferLayout, 0, array(slot.gbufferSet), []);
		drawMesh(slot.held, movingInstance, slot.heldBefore.buffer);
		foreach (h; f.opaque.slice()) drawMesh(find(h));
		drawMoving(f);
		cmdBuffer.bindPipeline(gbufferWaterPipeline, graphics);
		foreach (h; f.water.slice()) drawMesh(find(h));
		cmdBuffer.endRenderPass();
		cmdBuffer.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT)), [], []);
	}
}

private VkMemoryBarrier memoryBarrier(VkAccessFlags src, VkAccessFlags dst) {
	VkMemoryBarrier b;
	b.sType = VkStructureType.VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	b.srcAccessMask = src;
	b.dstAccessMask = dst;
	return b;
}

private import core.stdc.math : tanf;
