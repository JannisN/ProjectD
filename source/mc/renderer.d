module mc.renderer;

// Vulkan renderer with two back ends that draw the same triangle meshes:
//  - rasterizer: sun / moon shadow map, then a render pass with depth buffer: opaque blocks, then water.
//    Lit with that, the sky and block light of light.d and baked ambient occlusion
//  - path tracer: compute shader with hardware ray queries (bottom level acceleration structure per
//    chunk mesh, top level acceleration structure rebuilt every frame), followed by a denoiser
//    (temporal reprojection, a-trous wavelet filter, composite), see shaders/common.glsl
// Both render at settings.scale * window size and finish with temporal anti aliasing / upscaling (shaders/taa.comp).
// The heads up display (hud.d) is drawn on top at window resolution (shaders/hud.vert, hud.frag).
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
import mc.render_thread : Frame, MeshHandle, RenderSettings;
import mc.textures;
import mc.texture_images;
import png;
import core.stdc.string : memcpy, memset;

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
	@disable this(ref return scope GpuMesh rhs);
}

struct RasterPush {
	float[16] viewProj;
	float[4] camPos;
	float[4] sun;
	float[4] settings; // blocks that a texture covers
}
static assert(RasterPush.sizeof == 112); // (every device allows 128)

// see shaders/sky.frag
struct SkyPush {
	float[4] forward; // w: tan(fov / 2)
	float[4] right; // w: aspect ratio
	float[4] up; // w: time
	float[4] sun;
}

// uniform buffer of the rasterizer (std140, see shaders/raster_common.glsl)
struct ShadowParams {
	float[16] lightViewProj;
}

// uniform buffer of the path tracing passes (std140, see shaders/common.glsl)
struct FrameParams {
	float[4] pos;
	float[4] forward; // w: tan(fov/2)
	float[4] right; // w: aspect ratio
	float[4] up;
	float[4] prevPos;
	float[4] prevForward;
	float[4] prevRight;
	float[4] prevUp;
	float[4] sun;
	uint[4] misc; // frame number, bounces, width, height
	uint[4] settings; // discard history, maximum history length, blocks that a texture covers
	uint[4] target; // size of the output image, discard the anti aliasing history
}

struct PassPush {
	uint[4] pass; // index of the current buffers, a-trous iteration
}

// images of the path tracing / denoising passes
enum Target {
	// path tracer (render resolution)
	gbuf0, gbuf1, albedo, noisy, history0, history1, moments0, moments1, filtered0, filtered1,
	// result of the scene pass (render resolution) and the anti aliasing history (window resolution)
	sceneColor, sceneDepth, taa0, taa1,
	count
}
enum int firstSharedTarget = Target.sceneColor;

struct TargetImage {
	AllocatedResource!Image image;
	ImageView view;
}

enum uint atrousIterations = 4;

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
	CommandBuffer cmdBuffer;
	MemoryAllocator memoryAllocator;
	Queue* queue;
	Fence fence;

	// the times of the passes
	QueryPool queries;
	private bool canMeasure;
	private ulong timestampMask;
	private bool[GpuPass.count] measuredPass; // in this frame
	private FramePerf perf;
	private double meshBytes = 0;
	private uint meshCount;
	VkMemoryAllocateFlagsInfo flagsInfo;

	Surface surface;
	Swapchain swapchain;
	VkSurfaceCapabilitiesKHR capabilities;
	Vector!ImageView swapchainViews;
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
	Shader[4] rtShaders; // pathtrace, temporal, atrous, composite
	ComputePipeline[4] rtPipelines;
	DescriptorSetLayout rtSetLayout;
	DescriptorPool rtPool;
	DescriptorSet rtSet;
	PipelineLayout rtLayout;
	TargetImage[Target.count] targets;
	Shader taaShader;
	ComputePipeline taaPipeline;
	DescriptorSetLayout taaSetLayout;
	DescriptorPool taaPool;
	DescriptorSet taaSet;
	PipelineLayout taaLayout;
	Vector!(GpuMesh*) pending; // meshes whose acceleration structure is built in the next frame
	size_t pendingCount;
	AllocatedResource!Buffer frameBuffer;
	bool targetsNeedInit;
	Camera prevCamera;
	bool havePrevCamera;
	uint frameNumber;
	Tlas tlas;
	AllocatedResource!Buffer instanceBuffer;
	AllocatedResource!Buffer meshTable;

	TextureArray[2][textureSets] textures; // colors and normals of every set, loaded when they are needed
	private bool[textureSets] texturesLoaded;
	Sampler textureSampler;
	private int boundTextures = -1; // the set that the rasterizer uses

	Vector!(GpuMesh*) meshes; // all meshes, null = free slot
	private Vector!(GpuMesh*) byHandle; // the meshes of the game thread
	GpuMesh* playerMesh; // players and entities
	GpuMesh* heldMesh; // what the player holds in the hand

	// lighting of the rasterizer (declared after the resources it uses, so that it is destroyed first)
	Shader waterShader;
	Shader waterAbsorbShader;
	Shader shadowShader;
	RenderPass shadowRenderPass;
	AllocatedResource!Image shadowImage;
	ImageView shadowView;
	Framebuffer shadowFramebuffer;
	Sampler shadowSampler;
	AllocatedResource!Buffer shadowParams;
	DescriptorSetLayout rasterSetLayout;
	DescriptorPool rasterPool;
	DescriptorSet rasterSet;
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
	AllocatedResource!Buffer hudVertexBuffer;
	uint hudVertexCount;

	@disable this(ref return scope Renderer rhs);

	~this() {
		if (!initialized) return;
		vkDeviceWaitIdle(device.device);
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
		cmdBuffer = cmdPool.allocateCommandBuffer(VkCommandBufferLevel.VK_COMMAND_BUFFER_LEVEL_PRIMARY);
		memoryAllocator.device = &device;
		queue = &device.queues[0];
		fence = device.createFence();
		flagsInfo.sType = VkStructureType.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_FLAGS_INFO;
		flagsInfo.flags = VkMemoryAllocateFlagBits.VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT;

		enum string vertSource = import("raster_vert.spv");
		enum string fragSource = import("raster_frag.spv");
		vertShader = device.createShader(vertSource);
		fragShader = device.createShader(fragSource);
		createBuffer(frameBuffer, FrameParams.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT, false, 256);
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

		// the players are a dynamic mesh with a fixed size
		playerMesh = createMeshWithCapacity(null, 0, maxPlayerVertices);
		heldMesh = createMeshWithCapacity(null, 0, maxHeldVertices);
		playerMesh.dynamic = heldMesh.dynamic = true;
		return true;
	}

	private void initQueries() {
		uint bits = instance.physicalDevices[0].queueFamilyProperties[0].timestampValidBits;
		canMeasure = bits > 0;
		if (!canMeasure) return;
		timestampMask = bits >= 64 ? ulong.max : (1UL << bits) - 1;
		queries = QueryPool(device, VkQueryType.VK_QUERY_TYPE_TIMESTAMP, GpuPass.count * 2, 0);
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
			VkDescriptorSetLayoutBinding(2, image, 2, compute, null), // history
			VkDescriptorSetLayoutBinding(3, image, 1, compute, null), // swapchain image
			VkDescriptorSetLayoutBinding(4, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1, compute, null)
		));
		taaPool = device.createDescriptorPool(0, 1, array(
			VkDescriptorPoolSize(image, 5),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1)
		));
		taaSet = taaPool.allocateSet(taaSetLayout);
		taaLayout = device.createPipelineLayout(array(taaSetLayout), array(VkPushConstantRange(compute, 0, PassPush.sizeof)));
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
		createBuffer(shadowParams, ShadowParams.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT, false, 256);

		enum uniform = VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		enum sampled = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		enum fragment = VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;
		rasterSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, uniform, 1, fragment, null),
			VkDescriptorSetLayoutBinding(1, sampled, 1, fragment, null),
			VkDescriptorSetLayoutBinding(2, sampled, 1, fragment, null), // textures
			VkDescriptorSetLayoutBinding(3, sampled, 1, fragment, null) // normal maps
		));
		rasterPool = device.createDescriptorPool(0, 1, array(VkDescriptorPoolSize(uniform, 1), VkDescriptorPoolSize(sampled, 3)));
		rasterSet = rasterPool.allocateSet(rasterSetLayout);
		rasterSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, uniform, shadowParams.buffer),
			WriteDescriptorSet(1, 0, 1, sampled, shadowSampler.sampler, shadowView, readLayout)
		));
		rasterLayout = device.createPipelineLayout(array(rasterSetLayout), array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, RasterPush.sizeof)));
		shadowLayout = device.createPipelineLayout([], array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 16)));
		createShadowPipeline();
	}

	// depth only, positions from the light
	private void createShadowPipeline() {
		auto vertStage = shaderStageInfo(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, shadowShader, "main", [], 0, null);
		auto vertexInput = vertexInputState(
			array(VkVertexInputBindingDescription(0, Vertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX)),
			array(VkVertexInputAttributeDescription(0, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 0))
		);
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
		createBuffer(hudVertexBuffer, maxHudVertices * HudVertex.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT, false, 16);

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

		cmdBuffer.begin();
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
		cmdBuffer.end();
		queue.submit(cmdBuffer, fence);
		fence.wait();
		fence.reset();
		cmdBuffer.reset();
		staging.destroy();

		fontView = ImageView(device, fontImage, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, identityMapping(), range);
		VkSampler noSampler = null;
		hudSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, 0, 1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, noSampler, fontView, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL)
		));
	}

	// colors and normal maps of one set. Used by the current frame
	private void useTextures(int set) {
		enum sampled = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		enum layout = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		if (!texturesLoaded[set]) {
			texturesLoaded[set] = true;
			loadTextures(textures[set][0], set, false);
			loadTextures(textures[set][1], set, true);
		}
		if (boundTextures == set) return;
		boundTextures = set;
		rasterSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(2, 0, 1, sampled, textureSampler.sampler, textures[set][0].view, layout),
			WriteDescriptorSet(3, 0, 1, sampled, textureSampler.sampler, textures[set][1].view, layout)
		));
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
		cmdBuffer.begin();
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
		cmdBuffer.end();
		queue.submit(cmdBuffer, fence);
		fence.wait();
		fence.reset();
		cmdBuffer.reset();
		to.view = ImageView(device, to.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D_ARRAY, format, identityMapping(), range);
	}

	private void initPathTracer() {
		enum string traceSource = import("pathtrace_comp.spv");
		enum string temporalSource = import("temporal_comp.spv");
		enum string atrousSource = import("atrous_comp.spv");
		enum string compositeSource = import("composite_comp.spv");
		rtShaders[0] = device.createShader(traceSource);
		rtShaders[1] = device.createShader(temporalSource);
		rtShaders[2] = device.createShader(atrousSource);
		rtShaders[3] = device.createShader(compositeSource);
		enum compute = VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT;
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		rtSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, VkDescriptorType.VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR, 1, compute, null),
			VkDescriptorSetLayoutBinding(1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, compute, null),
			VkDescriptorSetLayoutBinding(2, image, 2, compute, null), // g-buffer
			VkDescriptorSetLayoutBinding(3, image, 1, compute, null), // albedo
			VkDescriptorSetLayoutBinding(4, image, 1, compute, null), // noisy light
			VkDescriptorSetLayoutBinding(5, image, 2, compute, null), // history
			VkDescriptorSetLayoutBinding(6, image, 2, compute, null), // moments
			VkDescriptorSetLayoutBinding(7, image, 2, compute, null), // filtered
			VkDescriptorSetLayoutBinding(8, image, 1, compute, null), // scene color
			VkDescriptorSetLayoutBinding(9, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1, compute, null),
			VkDescriptorSetLayoutBinding(10, image, 1, compute, null), // scene depth
			VkDescriptorSetLayoutBinding(11, VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, compute, null), // textures
			VkDescriptorSetLayoutBinding(12, VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, compute, null) // normal maps
		));
		rtPool = device.createDescriptorPool(0, 1, array(
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 2),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR, 1),
			VkDescriptorPoolSize(image, 13),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1),
			VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 1)
		));
		rtSet = rtPool.allocateSet(rtSetLayout);
		rtLayout = device.createPipelineLayout(array(rtSetLayout), array(VkPushConstantRange(compute, 0, PassPush.sizeof)));
		foreach (i; 0 .. 4) {
			rtPipelines[i] = device.createComputePipeline(rtShaders[i], "main", rtLayout, [], 0, null, null);
		}
		createBuffer(instanceBuffer, maxInstances * VkAccelerationStructureInstanceKHR.sizeof,
			VkBufferUsageFlagBits.VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_BUILD_INPUT_READ_ONLY_BIT_KHR, true, 16);
		createBuffer(meshTable, maxInstances * ulong.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, false, 16);
		tlas = Tlas(device, memoryAllocator);
		tlas.create(instanceBuffer.getDeviceAddress(), maxInstances);
	}

	// ---- buffers ----

	private void createBuffer(ref AllocatedResource!Buffer buffer, size_t size, VkBufferUsageFlags usage, bool deviceAddress, VkDeviceSize alignment) {
		buffer = AllocatedResource!Buffer(device.createBuffer(0, size, usage));
		VkMemoryPropertyFlags props = VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
		if (deviceAddress) {
			memoryAllocator.allocateAligned(buffer, props, alignment, flagsInfo);
		} else {
			memoryAllocator.allocateAligned(buffer, props, alignment);
		}
	}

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
		// (the gpu is idle between frames)
		foreach (i; 0 .. pendingCount) {
			if (pending[i] is m) pending[i] = null;
		}
		meshes[m.listIndex] = null;
		freeMesh(m);
	}

	private void freeMesh(GpuMesh* m) {
		meshBytes -= m.capacity * Vertex.sizeof;
		meshCount--;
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
		buildInfo.flags = VkBuildAccelerationStructureFlagBitsKHR.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT_KHR;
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
		writeBuffer(hudVertexBuffer, vertices.ptr, hudVertexCount * HudVertex.sizeof);
	}

	// ---- swapchain ----

	void resize(int width, int height) {
		if (width <= 0 || height <= 0) return;
		vkDeviceWaitIdle(device.device);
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

	private static VkFormat targetFormat(int i) {
		if (i == Target.albedo) return VkFormat.VK_FORMAT_R8G8B8A8_UNORM;
		if (i == Target.sceneColor || i == Target.taa0 || i == Target.taa1) return VkFormat.VK_FORMAT_R16G16B16A16_SFLOAT;
		if (i == Target.sceneDepth) return VkFormat.VK_FORMAT_R32_SFLOAT;
		return VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT;
	}

	private void createTargets() {
		foreach (i; 0 .. cast(int) Target.count) {
			if (i < firstSharedTarget && !rtSupported) continue;
			VkFormat format = targetFormat(i);
			bool windowSized = i == Target.taa0 || i == Target.taa1;
			uint w = windowSized ? extent.width : renderExtent.width;
			uint h = windowSized ? extent.height : renderExtent.height;
			VkImageUsageFlags usage = VkImageUsageFlagBits.VK_IMAGE_USAGE_STORAGE_BIT;
			if (i == Target.sceneColor || i == Target.sceneDepth) usage |= VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
			targets[i].image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(w, h, 1), 1, 1, VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, usage, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
			memoryAllocator.allocate(targets[i].image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
			targets[i].view = ImageView(device, targets[i].image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, identityMapping(), VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1));
		}
		targetsNeedInit = true;
		havePrevCamera = false;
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
		auto vertexInput = vertexInputState(
			array(VkVertexInputBindingDescription(0, Vertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX)),
			array(
				VkVertexInputAttributeDescription(0, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 0),
				VkVertexInputAttributeDescription(1, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, float.sizeof * 3),
				VkVertexInputAttributeDescription(2, 0, VkFormat.VK_FORMAT_R32_SFLOAT, float.sizeof * 6),
				VkVertexInputAttributeDescription(3, 0, VkFormat.VK_FORMAT_R16G16_UNORM, float.sizeof * 7), // sky and block light
				VkVertexInputAttributeDescription(4, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, float.sizeof * 8), // texture coordinates
				VkVertexInputAttributeDescription(5, 0, VkFormat.VK_FORMAT_R32_UINT, float.sizeof * 11) // material
			)
		);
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

	// Waits until there is an image to draw into. False: not yet, or needsResize is set
	bool acquire() {
		if (haveImage) return true;
		if (needsResize) return false;
		enum ulong patience = 100_000_000; // nanoseconds. A hidden window may never get an image
		imageIndex = swapchain.aquireNextImage(patience, null, fence);
		VkResult result = swapchain.result.result;
		if (result != VkResult.VK_SUCCESS && result != VkResult.VK_SUBOPTIMAL_KHR) {
			// the fence is not signaled in this case
			if (result != VkResult.VK_TIMEOUT && result != VkResult.VK_NOT_READY) needsResize = true;
			return false;
		}
		fence.wait();
		fence.reset();
		haveImage = true;
		return true;
	}

	// Records everything that the gpu has to do for a frame. False: there is no image to draw into
	bool prepare(ref Frame f) {
		bool resized = f.width != requestedWidth || f.height != requestedHeight || needsResize || f.settings.scale != settings.scale;
		bool changed = resized || f.settings.pathTracing != settings.pathTracing || f.settings.textures != settings.textures;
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
		setVertices(playerMesh, f.creatures.slice());
		setVertices(heldMesh, f.held.slice());
		setHud(f.hud.slice());
		draws = triangles = 0;
		measuredPass = false;

		Camera camera = f.camera;
		Vec3 sun = f.sun;
		uint maxHistory = f.maxHistory;
		bool resetHistory = discardHistory;
		discardHistory = false;
		bool pathTracing = settings.pathTracing, taaEnabled = settings.antiAliasing;

		float aspect = cast(float) extent.width / cast(float) extent.height;
		if (!havePrevCamera) {
			prevCamera = camera;
			resetHistory = true;
		}
		bool resetTaa = resetHistory || !taaEnabled;

		// the rasterizer jitters the projection, the path tracer jitters its rays
		float jitterX = 0, jitterY = 0;
		if (taaEnabled && !pathTracing) {
			jitterX = halton(frameNumber % 16 + 1, 2) - 0.5f;
			jitterY = halton(frameNumber % 16 + 1, 3) - 0.5f;
		}

		FrameParams params;
		setCamera(params.pos, params.forward, params.right, params.up, camera, aspect);
		setCamera(params.prevPos, params.prevForward, params.prevRight, params.prevUp, prevCamera, aspect);
		params.sun[0] = sun.x;
		params.sun[1] = sun.y;
		params.sun[2] = sun.z;
		params.sun[3] = f.time; // twinkling of the stars
		params.misc[0] = frameNumber;
		params.misc[1] = 3; // bounces
		params.misc[2] = renderExtent.width;
		params.misc[3] = renderExtent.height;
		params.settings[0] = resetHistory ? 1 : 0;
		params.settings[1] = maxHistory < 1 ? 1 : maxHistory;
		params.settings[2] = textureBlocks[settings.textures];
		params.target[0] = extent.width;
		params.target[1] = extent.height;
		params.target[2] = resetTaa ? 1 : 0;
		writeBuffer(frameBuffer, &params, FrameParams.sizeof);

		cmdBuffer.begin();
		if (canMeasure) cmdBuffer.resetQueryPool(queries, 0, GpuPass.count * 2);
		auto colorRange = VkImageSubresourceRange(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1);
		if (targetsNeedInit) {
			targetsNeedInit = false;
			foreach (i; 0 .. cast(int) Target.count) {
				if (i < firstSharedTarget && !rtSupported) continue;
				cmdBuffer.pipelineBarrier(
					VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
					0, [], [],
					array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, targets[i].image.image, colorRange))
				);
			}
		}
		if (pathTracing) {
			recordPathTracing(f);
		} else {
			recordShadows(f);
			recordRaster(f, aspect, jitterX, jitterY);
		}
		beginPass(GpuPass.antialiasing);
		recordTaa(imageIndex);
		endPass(GpuPass.antialiasing);
		beginPass(GpuPass.hud);
		recordHud(imageIndex);
		endPass(GpuPass.hud);
		cmdBuffer.end();
		prevCamera = camera;
		havePrevCamera = true;
		return true;
	}

	// the gpu draws the frame, returns when it is finished
	void submit() {
		queue.submit(cmdBuffer, fence);
		fence.wait();
		fence.reset();
		cmdBuffer.reset();
		readTimes();

		// the acceleration structures of new meshes are built
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) pending[i].scratch.destroy();
			pending[i] = null;
		}
		pendingCount = 0;
		frameNumber++;
	}

	void present() {
		haveImage = false;
		if (queue.present(swapchain, imageIndex) != VkResult.VK_SUCCESS) needsResize = true;
	}

	// ---- measuring ----

	// the time between the two is measured. Every pass at most once per frame
	private void beginPass(GpuPass pass) {
		if (!canMeasure) return;
		measuredPass[pass] = true;
		cmdBuffer.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, queries, pass * 2);
	}
	private void endPass(GpuPass pass) {
		if (canMeasure) cmdBuffer.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, queries, pass * 2 + 1);
	}

	private void readTimes() {
		perf.gpu = 0;
		perf.gpuTotal = 0;
		if (!canMeasure) return;
		double toMs = instance.physicalDevices[0].properties.limits.timestampPeriod * 1e-6;
		ulong first = 0, last = 0;
		foreach (i; 0 .. cast(int) GpuPass.count) {
			if (!measuredPass[i]) continue;
			ulong[2] t;
			// the frame is finished, so they are there
			if (queries.getResults(i * 2, 2, t.sizeof, t.ptr, ulong.sizeof, VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT) != VkResult.VK_SUCCESS) continue;
			if (first == 0) first = t[0];
			last = t[1];
			perf.gpu[i] = cast(float) (((t[1] - t[0]) & timestampMask) * toMs);
		}
		perf.gpuTotal = cast(float) (((last - first) & timestampMask) * toMs);
	}

	// what is known about the frame that was drawn last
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
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		enum general = VkImageLayout.VK_IMAGE_LAYOUT_GENERAL;
		VkSampler noSampler = null;
		taaSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, 0, 1, image, noSampler, targets[Target.sceneColor].view, general),
			WriteDescriptorSet(1, 0, 1, image, noSampler, targets[Target.sceneDepth].view, general),
			WriteDescriptorSet(2, 0, 1, image, noSampler, targets[Target.taa0].view, general),
			WriteDescriptorSet(2, 1, 1, image, noSampler, targets[Target.taa1].view, general),
			WriteDescriptorSet(3, 0, 1, image, noSampler, swapchainViews[imageIndex], general),
			WriteDescriptorSet(4, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, frameBuffer.buffer),
		));
		colorBarrier(imageIndex,
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
			0, VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT,
			VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL);
		PassPush push;
		push.pass[0] = frameNumber & 1;
		cmdBuffer.bindPipeline(taaPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE);
		cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE, taaLayout, 0, array(taaSet), []);
		cmdBuffer.pushConstants(taaLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT, 0, PassPush.sizeof, &push);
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
			cmdBuffer.bindVertexBuffers(0, array(hudVertexBuffer.buffer), array(cast(ulong) 0));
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
		writeBuffer(shadowParams, &params, ShadowParams.sizeof);

		VkClearValue depthClear;
		depthClear.depthStencil = VkClearDepthStencilValue(1.0f, 0);
		beginPass(GpuPass.shadow);
		cmdBuffer.beginRenderPass(shadowRenderPass, shadowFramebuffer, VkRect2D(VkOffset2D(0, 0), VkExtent2D(shadowMapSize, shadowMapSize)),
			array(depthClear), VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		cmdBuffer.bindPipeline(shadowPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		cmdBuffer.pushConstants(shadowLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 16, params.lightViewProj.ptr);
		foreach (h; f.shadows.slice()) drawMesh(find(h));
		drawMesh(playerMesh); // players and entities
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
		cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS, rasterLayout, 0, array(rasterSet), []);
		foreach (h; f.opaque.slice()) drawMesh(find(h));
		drawMesh(playerMesh);
		drawMesh(heldMesh);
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

	private void drawMesh(GpuMesh* m) {
		if (m is null || m.vertexCount == 0) return;
		cmdBuffer.bindVertexBuffers(0, array(m.vertexBuffer.buffer), array(cast(ulong) 0));
		cmdBuffer.draw(m.vertexCount, 1, 0, 0);
		draws++;
		triangles += m.vertexCount / 3;
	}

	private void recordPathTracing(ref Frame f) {
		// instances: all meshes of the draw list and the players
		uint count = 0;
		auto instances = cast(VkAccelerationStructureInstanceKHR*) malloc(maxInstances * VkAccelerationStructureInstanceKHR.sizeof);
		auto addresses = cast(ulong*) malloc(maxInstances * ulong.sizeof);
		scope (exit) {
			free(instances);
			free(addresses);
		}
		// mask 1: solid, 2: water, 4: in the hand of the player (both are only seen by the camera rays)
		void addInstance(GpuMesh* m, uint mask) {
			if (m is null || m.vertexCount == 0 || count >= maxInstances) return;
			triangles += m.vertexCount / 3;
			ensureBlas(m);
			VkAccelerationStructureInstanceKHR instance;
			memset(&instance, 0, instance.sizeof);
			instance.transform.matrix[0][0] = 1.0f;
			instance.transform.matrix[1][1] = 1.0f;
			instance.transform.matrix[2][2] = 1.0f;
			instance.instanceCustomIndex = count;
			instance.mask = mask;
			instance.flags = cast(VkGeometryInstanceFlagsKHR) VkGeometryInstanceFlagBitsKHR.VK_GEOMETRY_INSTANCE_TRIANGLE_FACING_CULL_DISABLE_BIT_KHR;
			instance.accelerationStructureReference = m.blasAddress;
			instances[count] = instance;
			addresses[count] = m.vertexBuffer.getDeviceAddress();
			count++;
		}
		foreach (h; f.opaque.slice()) addInstance(find(h), 1);
		foreach (h; f.water.slice()) addInstance(find(h), 2);
		addInstance(playerMesh, 1);
		addInstance(heldMesh, 4);
		writeBuffer(instanceBuffer, instances, count * VkAccelerationStructureInstanceKHR.sizeof);
		writeBuffer(meshTable, addresses, count * ulong.sizeof);

		// new meshes
		beginPass(GpuPass.acceleration);
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) buildBlas(pending[i]);
		}
		if (playerMesh.vertexCount > 0) buildBlas(playerMesh);
		if (heldMesh.vertexCount > 0) buildBlas(heldMesh);
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
			0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_WRITE_BIT_KHR, VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_READ_BIT_KHR)),
			[], []
		);
		tlas.build(instanceBuffer.getDeviceAddress(), count, cmdBuffer);
		cmdBuffer.pipelineBarrier(
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
			0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_WRITE_BIT_KHR, VkAccessFlagBits.VK_ACCESS_ACCELERATION_STRUCTURE_READ_BIT_KHR)),
			[], []
		);
		endPass(GpuPass.acceleration);

		enum sampled = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		enum readOnly = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		VkWriteDescriptorSetAccelerationStructureKHR asInfo = writeAccelerationStructure(tlas.tlas);
		enum image = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		enum general = VkImageLayout.VK_IMAGE_LAYOUT_GENERAL;
		VkSampler noSampler = null;
		rtSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, VkDescriptorType.VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR, 1, asInfo),
			WriteDescriptorSet(1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, meshTable.buffer),
			WriteDescriptorSet(2, 0, 1, image, noSampler, targets[Target.gbuf0].view, general),
			WriteDescriptorSet(2, 1, 1, image, noSampler, targets[Target.gbuf1].view, general),
			WriteDescriptorSet(3, 0, 1, image, noSampler, targets[Target.albedo].view, general),
			WriteDescriptorSet(4, 0, 1, image, noSampler, targets[Target.noisy].view, general),
			WriteDescriptorSet(5, 0, 1, image, noSampler, targets[Target.history0].view, general),
			WriteDescriptorSet(5, 1, 1, image, noSampler, targets[Target.history1].view, general),
			WriteDescriptorSet(6, 0, 1, image, noSampler, targets[Target.moments0].view, general),
			WriteDescriptorSet(6, 1, 1, image, noSampler, targets[Target.moments1].view, general),
			WriteDescriptorSet(7, 0, 1, image, noSampler, targets[Target.filtered0].view, general),
			WriteDescriptorSet(7, 1, 1, image, noSampler, targets[Target.filtered1].view, general),
			WriteDescriptorSet(8, 0, 1, image, noSampler, targets[Target.sceneColor].view, general),
			WriteDescriptorSet(9, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, frameBuffer.buffer),
			WriteDescriptorSet(10, 0, 1, image, noSampler, targets[Target.sceneDepth].view, general),
			WriteDescriptorSet(11, 0, 1, sampled, textureSampler.sampler, textures[settings.textures][0].view, readOnly),
			WriteDescriptorSet(12, 0, 1, sampled, textureSampler.sampler, textures[settings.textures][1].view, readOnly),
		));

		cmdBuffer.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE, rtLayout, 0, array(rtSet), []);
		uint groupsX = (renderExtent.width + 7) / 8, groupsY = (renderExtent.height + 7) / 8;
		uint current = frameNumber & 1;
		void pass(uint pipeline, uint iteration) {
			PassPush push;
			push.pass[0] = current;
			push.pass[1] = iteration;
			cmdBuffer.bindPipeline(rtPipelines[pipeline], VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE);
			cmdBuffer.pushConstants(rtLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT, 0, PassPush.sizeof, &push);
			cmdBuffer.dispatch(groupsX, groupsY, 1);
			// the next pass reads what this one wrote
			cmdBuffer.pipelineBarrier(
				VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
				0, array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT)), [], []
			);
		}
		beginPass(GpuPass.pathtrace);
		pass(0, 0);
		endPass(GpuPass.pathtrace);
		beginPass(GpuPass.temporal);
		pass(1, 0); // accumulates the frames
		endPass(GpuPass.temporal);
		beginPass(GpuPass.filter);
		foreach (i; 0 .. atrousIterations) pass(2, i);
		endPass(GpuPass.filter);
		beginPass(GpuPass.composite);
		pass(3, atrousIterations & 1); // the final filtered image is at this index
		endPass(GpuPass.composite);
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
