module mc.renderer;

// Vulkan renderer with two back ends that draw the same triangle meshes:
//  - rasterizer: render pass with depth buffer, flat shaded with baked ambient occlusion
//  - path tracer: compute shader with hardware ray queries (bottom level acceleration structure per
//    chunk mesh, top level acceleration structure rebuilt every frame), followed by a denoiser
//    (temporal reprojection, a-trous wavelet filter, composite), see shaders/common.glsl
// Both render at renderScale * window size and finish with temporal anti aliasing / upscaling (shaders/taa.comp).

import vulkan;
import vulkan_core;
import vulkan_tools;
import glfw3;
import functions;
import utils;
import mc.mesh;
import mc.vmath;
import core.stdc.string : memcpy, memset;

enum uint maxInstances = 2048;
enum uint maxPlayerVertices = 16 * 6 * 6 * 4 * 6; // generous capacity for the player models
enum float nearPlane = 0.05f;
enum float farPlane = 400.0f;

// a triangle mesh on the gpu
struct GpuMesh {
	AllocatedResource!Buffer vertexBuffer;
	uint vertexCount; // vertices in use
	uint capacity; // vertices that fit into the buffer
	uint listIndex;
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
}
static assert(RasterPush.sizeof == 96);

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
	uint[4] settings; // discard history, maximum history length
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

struct Renderer {
	bool rtSupported; // the device can ray trace
	bool pathTracing; // current mode
	bool initialized;
	VkExtent2D extent; // window
	VkExtent2D renderExtent; // scene resolution
	float renderScale = 1.0f;
	bool taaEnabled = true;

	Instance instance;
	Device device;
	CommandPool cmdPool;
	CommandBuffer cmdBuffer;
	MemoryAllocator memoryAllocator;
	Queue* queue;
	Fence fence;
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

	Vector!(GpuMesh*) meshes; // all meshes, null = free slot
	GpuMesh* playerMesh;
	Vector!(GpuMesh*) drawList; // meshes of the current frame
	size_t drawCount;

	@disable this(ref return scope Renderer rhs);

	~this() {
		if (!initialized) return;
		vkDeviceWaitIdle(device.device);
		foreach (i; 0 .. meshes.length) {
			if (meshes[i] !is null) freeMesh(meshes[i]);
		}
	}

	// ---- setup ----

	bool initialize(Window)(ref Window window, bool wantPathTracing) {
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
		pathTracing = wantPathTracing && rtSupported;

		VkPhysicalDeviceFeatures features;
		features.shaderStorageImageWriteWithoutFormat = VK_TRUE;
		features.shaderStorageImageReadWithoutFormat = VK_TRUE;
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
		initTaa();
		rasterLayout = device.createPipelineLayout([], array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, RasterPush.sizeof)));

		if (rtSupported) {
			initPathTracer();
		}
		surface = window.createVulkanSurface(instance);
		initialized = true;
		int w, h;
		glfwGetFramebufferSize(window.window, &w, &h);
		createSwapchain(w, h);

		// the players are a dynamic mesh with a fixed size, unused vertices are degenerate triangles
		playerMesh = createMeshWithCapacity(null, 0, maxPlayerVertices);
		return true;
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
			VkDescriptorSetLayoutBinding(10, image, 1, compute, null) // scene depth
		));
		rtPool = device.createDescriptorPool(0, 1, array(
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

	GpuMesh* createMesh(const(Vertex)[] vertices) {
		if (vertices.length == 0) return null;
		return createMeshWithCapacity(vertices.ptr, cast(uint) vertices.length, cast(uint) vertices.length);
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

	void destroyMesh(GpuMesh* m) {
		if (m is null) return;
		// (the gpu is idle between frames)
		foreach (i; 0 .. pendingCount) {
			if (pending[i] is m) pending[i] = null;
		}
		meshes[m.listIndex] = null;
		freeMesh(m);
	}

	private void freeMesh(GpuMesh* m) {
		m.destroy();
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
		if (m !is playerMesh) {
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
		cmdBuffer.buildAccelerationStructures((&buildInfo)[0 .. 1], array(&m.rangeInfo));
	}

	// ---- per frame data ----

	void beginDrawList() {
		drawCount = 0;
	}

	void addToDrawList(GpuMesh* m) {
		if (m is null || m.vertexCount == 0) return;
		if (drawCount >= maxInstances - 1) return;
		if (drawList.length <= drawCount) drawList.resize(drawCount + 16);
		drawList[drawCount++] = m;
	}

	// replaces the player models, the vertices of all players
	void setPlayers(const(Vertex)[] vertices) {
		uint n = cast(uint) (vertices.length > maxPlayerVertices ? maxPlayerVertices : vertices.length);
		playerMesh.vertexCount = n;
		// write the whole buffer, unused vertices are zero (degenerate triangles)
		Memory* memory = &cast(Memory) playerMesh.vertexBuffer.allocatedMemory.allocatorList.memory;
		size_t total = playerMesh.capacity * Vertex.sizeof;
		ubyte* p = cast(ubyte*) memory.map(playerMesh.vertexBuffer.allocatedMemory.allocation.offset, total);
		memset(p, 0, total);
		if (n > 0) memcpy(p, vertices.ptr, n * Vertex.sizeof);
		memory.unmap();
	}

	// ---- swapchain ----

	void resize(int width, int height) {
		if (width <= 0 || height <= 0) return;
		vkDeviceWaitIdle(device.device);
		createSwapchain(width, height);
	}

	private void createSwapchain(int width, int height) {
		swapchainViews.resize(0);
		sceneFramebuffer.destroy();
		depthView.destroy();
		depthImage.destroy();
		rasterPipeline.destroy();
		destroyTargets();

		capabilities = instance.physicalDevices[0].getSurfaceCapabilities(surface);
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

		renderExtent.width = cast(uint) (extent.width * renderScale);
		renderExtent.height = cast(uint) (extent.height * renderScale);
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
	}

	// 1.0 = native resolution, smaller values render less pixels and upscale them
	void setScale(float scale) {
		if (scale < 0.25f) scale = 0.25f;
		if (scale > 1.0f) scale = 1.0f;
		renderScale = scale;
		if (initialized) resize(cast(int) extent.width, cast(int) extent.height);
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
				VkVertexInputAttributeDescription(2, 0, VkFormat.VK_FORMAT_R32_SFLOAT, float.sizeof * 6)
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
	}

	// ---- drawing ----

	// path tracer: resetHistory throws away the accumulated lighting, maxHistory limits how many frames are averaged
	// returns false if nothing was presented
	bool render(ref Camera camera, Vec3 sun, bool resetHistory, uint maxHistory) {
		if (extent.width == 0 || extent.height == 0) return false;
		uint imageIndex = swapchain.aquireNextImage(null, fence);
		if (swapchain.result.result != VkResult.VK_SUCCESS && swapchain.result.result != VkResult.VK_SUBOPTIMAL_KHR) {
			// the fence is not signaled in this case
			resize(cast(int) extent.width, cast(int) extent.height);
			return false;
		}
		fence.wait();
		fence.reset();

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
		params.misc[0] = frameNumber;
		params.misc[1] = 3; // bounces
		params.misc[2] = renderExtent.width;
		params.misc[3] = renderExtent.height;
		params.settings[0] = resetHistory ? 1 : 0;
		params.settings[1] = maxHistory < 1 ? 1 : maxHistory;
		params.target[0] = extent.width;
		params.target[1] = extent.height;
		params.target[2] = resetTaa ? 1 : 0;
		writeBuffer(frameBuffer, &params, FrameParams.sizeof);

		cmdBuffer.begin();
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
			recordPathTracing(imageIndex);
		} else {
			recordRaster(camera, sun, aspect, jitterX, jitterY);
		}
		recordTaa(imageIndex);
		cmdBuffer.end();
		queue.submit(cmdBuffer, fence);
		fence.wait();
		fence.reset();
		auto presentResult = queue.present(swapchain, imageIndex);
		cmdBuffer.reset();

		// the acceleration structures of new meshes are built
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) pending[i].scratch.destroy();
			pending[i] = null;
		}
		pendingCount = 0;
		prevCamera = camera;
		havePrevCamera = true;
		frameNumber++;
		if (presentResult != VkResult.VK_SUCCESS) {
			resize(cast(int) extent.width, cast(int) extent.height);
		}
		return true;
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
		colorBarrier(imageIndex,
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
			VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT, 0,
			VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, VkImageLayout.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
	}

	private void recordRaster(ref Camera camera, Vec3 sun, float aspect, float jitterX, float jitterY) {
		RasterPush push;
		push.viewProj = viewProjection(camera, aspect, nearPlane, farPlane, jitterX, jitterY, renderExtent.width, renderExtent.height);
		push.camPos[0] = camera.pos.x;
		push.camPos[1] = camera.pos.y;
		push.camPos[2] = camera.pos.z;
		push.sun[0] = sun.x;
		push.sun[1] = sun.y;
		push.sun[2] = sun.z;

		float day = dayFactor(sun);
		float clearR = 0.02f + (0.55f - 0.02f) * day, clearG = 0.03f + (0.72f - 0.03f) * day, clearB = 0.06f + (0.95f - 0.06f) * day;
		VkClearValue depthClear;
		depthClear.depthStencil = VkClearDepthStencilValue(1.0f, 0);
		cmdBuffer.beginRenderPass(renderPass, sceneFramebuffer, VkRect2D(VkOffset2D(0, 0), renderExtent),
			array(VkClearValue(VkClearColorValue([clearR, clearG, clearB, 1.0f])), VkClearValue(VkClearColorValue([1e6f, 0.0f, 0.0f, 0.0f])), depthClear), VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE);
		cmdBuffer.bindPipeline(rasterPipeline, VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS);
		cmdBuffer.pushConstants(rasterLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, 0, RasterPush.sizeof, &push);
		foreach (i; 0 .. drawCount) {
			drawMesh(drawList[i]);
		}
		drawMesh(playerMesh);
		cmdBuffer.endRenderPass();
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
	}

	private void recordPathTracing(uint imageIndex) {
		// instances: all meshes of the draw list and the players
		uint count = 0;
		auto instances = cast(VkAccelerationStructureInstanceKHR*) malloc(maxInstances * VkAccelerationStructureInstanceKHR.sizeof);
		auto addresses = cast(ulong*) malloc(maxInstances * ulong.sizeof);
		scope (exit) {
			free(instances);
			free(addresses);
		}
		void addInstance(GpuMesh* m) {
			ensureBlas(m);
			VkAccelerationStructureInstanceKHR instance;
			memset(&instance, 0, instance.sizeof);
			instance.transform.matrix[0][0] = 1.0f;
			instance.transform.matrix[1][1] = 1.0f;
			instance.transform.matrix[2][2] = 1.0f;
			instance.instanceCustomIndex = count;
			instance.mask = 0xFF;
			instance.flags = cast(VkGeometryInstanceFlagsKHR) VkGeometryInstanceFlagBitsKHR.VK_GEOMETRY_INSTANCE_TRIANGLE_FACING_CULL_DISABLE_BIT_KHR;
			instance.accelerationStructureReference = m.blasAddress;
			instances[count] = instance;
			addresses[count] = m.vertexBuffer.getDeviceAddress();
			count++;
		}
		foreach (i; 0 .. drawCount) {
			addInstance(drawList[i]);
		}
		bool playersVisible = playerMesh.vertexCount > 0;
		if (playersVisible) addInstance(playerMesh);
		writeBuffer(instanceBuffer, instances, count * VkAccelerationStructureInstanceKHR.sizeof);
		writeBuffer(meshTable, addresses, count * ulong.sizeof);

		// new meshes
		foreach (i; 0 .. pendingCount) {
			if (pending[i] !is null) buildBlas(pending[i]);
		}
		if (playersVisible) {
			buildBlas(playerMesh);
		}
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
		pass(0, 0); // path tracing
		pass(1, 0); // temporal accumulation
		foreach (i; 0 .. atrousIterations) {
			pass(2, i); // spatial filter
		}
		pass(3, atrousIterations & 1); // composite, the final filtered image is at this index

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
