module sandbox.renderer;

// Vulkan rasterizer. It only knows meshes, instances and a camera (see Scene), so that a better renderer can take its
// place without changes in the game. The passes of a frame:
//   shadows   the distance to the sun, three areas around the camera next to each other in one image
//   opaque    sky, terrain, grass, bodies into a picture with real brightness (HDR)
//   occlusion how much light reaches corners, at half the size
//   water     reads a copy of that picture for refraction and reflections, then spray, smoke and ghosts
//   glow      smaller and smaller copies of the picture
//   final     tone mapping and smooth edges into the image of the window, heads up display
// The passes from opaque to glow draw into a part of their images that shrinks when the graphics card is too slow.
// Two frames are in flight, what the processor writes exists twice (FrameSlot).

import vulkan;
import vulkan_core;
import vulkan_tools;
import functions;
import utils;
import png;
import sandbox.math : Vec3, Mat4, List, min, max, clamp, dot, cross, floor, sinf, cosf, pi, normalize;
import sandbox.shapes;
import sandbox.terrain : Vertex, Mesh, Tuft, sizeX, sizeY, sizeZ, nodeIndex;
import sandbox.display : NodeBox;
import sandbox.water : WaterPatch, patchCells;
import sandbox.trees : taper;
import sandbox.hud : HudVertex;
import core.stdc.stdio : FILE, fopen, fclose, fprintf, fwrite;
import core.stdc.stdlib : getenv, malloc, free;
import core.stdc.string : memcpy;

struct Camera {
	Vec3 position, forward, right, up;
	float tanHalfFov = 0.7f;
}

// row major 3x4 matrix and color
struct Instance3D {
	float[12] matrix = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0];
	float[4] tint = [1, 1, 1, 1];

	this(Vec3 position, Vec3 x, Vec3 y, Vec3 z, Vec3 color, float alpha = 1) {
		matrix = [x.x, y.x, z.x, position.x, x.y, y.y, z.y, position.y, x.z, y.z, z.z, position.z];
		tint = [color.x, color.y, color.z, alpha];
	}
}

// a soft spot
struct Sprite {
	Vec3 position;
	float radius = 0;
	float[4] color = [1, 1, 1, 1];
	Vec3 motion;
	float drop = 0; // 1: a drop, drawn out along the motion
}

// what the camera can see at a width / height of the picture
struct View {
	Vec3 position;
	Vec3[4] planes;

	this(ref const Camera eye, float aspect) {
		float tanX = eye.tanHalfFov * aspect, tanY = eye.tanHalfFov;
		position = eye.position;
		planes = [normalize(eye.right + eye.forward * tanX), normalize(eye.forward * tanX - eye.right), normalize(eye.up + eye.forward * tanY), normalize(eye.forward * tanY - eye.up)];
	}
	bool sees(Vec3 center, float radius) const {
		foreach (p; planes) if (dot(p, center - position) < -radius) return false;
		return true;
	}
}

// everything that is drawn in a frame
struct Scene {
	Camera camera;
	Vec3 sun;
	float time = 0;
	float fogDistance = 260;
	List!Instance3D[ShapeKind.max + 1] solid, ghosts; // by the shape. The alpha of solid ones is 2 + material, see solid.frag
	List!Instance3D trunks; // of trees
	List!Instance3D[3] leaves; // near, farther, far away. A ball each, the alpha is a random number
	List!Sprite sprites;
	Mesh* water; // in caves
	List!WaterPatch patches; // everywhere else
	const(float)* field; // distances of the terrain, see display.d
	List!NodeBox* fieldChanges; // what is new in them, draw() empties it
	const(void)[] moisture; // for every column of the terrain, see Moisture in water.d
	bool underWater;
	float seaLevel = 0;
	HudVertex[] hud;

	void clear() {
		foreach (ref l; solid) l.clear();
		foreach (ref l; ghosts) l.clear();
		sprites.clear();
		trunks.clear();
		foreach (ref l; leaves) l.clear();
	}
}

private enum float nearPlane = 0.06f, farPlane = 900;
private enum uint framesInFlight = 2;

private immutable uint[3] leafCards = [380, 170, 60]; // per ball, the same numbers in leaves.glsl
private enum int cascades = 3;
private enum uint shadowSize = 2048; // of one cascade
private immutable float[cascades] shadowRadius = [11, 36, 110];
private enum float shadowDepth = 160;
private enum float grassDistance = 46;
private enum float dividedDistance = 20; // the triangles of the terrain are divided up to here, see terrain.tesc
// the order of the layers in materials.glsl. The files are made by textures/pack.py
private enum string[11] textureNames = ["leafy_grass", "brown_mud_dry", "gravelly_sand", "cliff_side", "rock_face_03", "ganges_river_pebbles",
	"bark_brown_02", "raw_plank_wall", "castle_wall_slates", "rusty_metal_04", "twig"];
private enum int textureSize = 1024, textureLevels = 11;
private enum int glowLevels = 6; // each half as large as the one before
private enum float gpuTime = 14; // ms per frame, for 60 frames per second

// "Frame" in common.glsl
private struct FrameData {
	Mat4 viewProjection;
	Mat4[cascades] shadow;
	float[4] camera, sun, right, up, forward, screen, water;
	Mat4 before;
	float[4] past;
}

private struct GpuMesh {
	AllocatedResource!Buffer buffer; // vertices, then indices
	uint indexCount;
	size_t indexOffset, tuftOffset;
	uint tuftCount;
	Vec3 center;
	float radius = 0;
	@disable this(ref return scope GpuMesh rhs);
}

private struct DynamicBuffer {
	AllocatedResource!Buffer buffer;
	size_t capacity;
	@disable this(ref return scope DynamicBuffer rhs);
}

private struct FrameSlot {
	CommandBuffer commands;
	Fence fence;
	Semaphore imageReady;
	bool busy;
	DynamicBuffer frameData, moisture, sprites, instances, water, patches, hud, capture, field;
	VkDescriptorSet set;
	size_t waterIndexOffset;
	List!VkBufferImageCopy fieldCopies; // from the buffer field
	List!(GpuMesh*) garbage; // the frame before may still show them
	const(char)* captureFile;
	@disable this(ref return scope FrameSlot rhs);
}

private enum Pipeline { shadow, dividedShadow, sky, terrain, dividedTerrain, solid, grass, leaves, leafShadow, ghost, water, surface, sprite, occlusion, shade, rays, temporal, final_, hud, count }

// an image that is drawn into and read afterwards
private struct Target {
	AllocatedResource!Image image;
	ImageView view;
	@disable this(ref return scope Target rhs);
}

struct Renderer {
	bool ready, needsResize;
	VkExtent2D extent;

	// (destroyed from the last to the first)
	Instance instance;
	Device device;
	CommandPool pool;
	CommandBuffer setupCommands;
	MemoryAllocator allocator;
	Queue* queue;
	Fence setupFence;
	Surface surface;
	VkFormat colorFormat = VkFormat.VK_FORMAT_B8G8R8A8_UNORM;
	Swapchain swapchain;
	Vector!ImageView views;
	Vector!Semaphore renderDone;
	RenderPass shadowPass, opaquePass, waterPass, finalPass;
	Sampler smooth, compare;
	Target shadowMap, color, depth, colorCopy, depthCopy;
	Framebuffer shadowBuffer, opaqueBuffer, waterBuffer;
	Vector!Framebuffer framebuffers;
	RenderPass occlusionPass;
	Target occlusion, glow;
	Target[framesInFlight] joined; // the picture together with the ones before, a slot reads the one of the other slot
	Framebuffer[framesInFlight] joinedBuffers;
	RenderPass temporalPass;
	private bool joinedBegun, havePast;
	private Mat4 lastView;
	private float[2] lastPart;
	Framebuffer occlusionBuffer;
	Sampler mipped;
	QueryPool timers; // two per slot
	Target colorMaps, surfaceMaps; // layers with the photos of materials
	Sampler photo;
	Target field; // distances of the terrain
	Sampler nearest;
	bool canDivide; // tessellation shaders
	private bool onProcessor; // no graphics card, but a program
	private float anisotropy = 1;
	private bool fieldBegun;

	Shader solidVert, solidFrag, terrainVert, terrainTesc, terrainTese, terrainFrag, shadowVert, grassVert, grassFrag, waterVert, surfaceVert, waterFrag, spriteVert, spriteFrag;
	Shader skyVert, skyFrag, finalVert, finalFrag, displayVert, temporalFrag, hudVert, hudFrag, occlusionFrag, shadeFrag, raysFrag, leavesVert, leavesFrag, leafShadowVert;
	DescriptorSetLayout sceneSetLayout;
	DescriptorPool scenePool;
	PipelineLayout sceneLayout, hudLayout;
	AllocatedResource!Image fontImage;
	ImageView fontView;
	DescriptorSetLayout hudSetLayout;
	DescriptorPool hudPool;
	DescriptorSet hudSet;
	GraphicsPipeline[Pipeline.count] pipelines;

	GpuMesh*[ShapeKind.max + 1] shapeMeshes;
	List!(GpuMesh*) chunks; // null: empty
	GpuMesh* patch, trunk;
	FrameSlot[framesInFlight] slots;
	uint frame;
	uint drawnTriangles;
	float scale = 1; // size of the picture before it is stretched to the window
	float gpuMilliseconds = 0;
	float fixedScale = 0; // not 0: does not change
	bool wholeShadows; // draws all shadows in every frame
	VkExtent2D part; // of the images that is used, extent * scale
	private double tick = 0; // ns
	private const(char)* captureNext;

	@disable this(ref return scope Renderer rhs);

	~this() {
		if (!ready) return;
		vkDeviceWaitIdle(device.device);
		foreach (ref s; slots) sweep(s);
		foreach (m; chunks[]) destroyMesh(m);
		foreach (m; shapeMeshes) destroyMesh(m);
		destroyMesh(patch);
		destroyMesh(trunk);
	}

	bool initialize(Window)(ref Window window, int width, int height) {
		const(char)*[1] layerStorage = ["VK_LAYER_KHRONOS_validation"];
		const(char)* validation = getenv("SANDBOX_VALIDATION");
		const(char)*[] layers = layerStorage[0 .. validation !is null && validation[0] == '1' ? 1 : 0];
		instance = Instance("sandbox", 1, VK_API_VERSION_1_1, layers, window.getRequiredExtensions());
		if (instance.physicalDevices.length == 0) {
			writeln("no vulkan device found");
			return false;
		}
		VkPhysicalDeviceFeatures features;
		onProcessor = instance.physicalDevices[0].properties.deviceType == VkPhysicalDeviceType.VK_PHYSICAL_DEVICE_TYPE_CPU;
		canDivide = instance.physicalDevices[0].features.tessellationShader == VK_TRUE;
		const(char)* plain = getenv("SANDBOX_NO_TESSELLATION");
		if (plain !is null && plain[0] == '1') canDivide = false;
		if (canDivide) {
			features.tessellationShader = VK_TRUE;
			sceneStages |= VkShaderStageFlagBits.VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT;
			cascadeStages = sceneStages & ~VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;
		}
		if (instance.physicalDevices[0].features.samplerAnisotropy == VK_TRUE) {
			features.samplerAnisotropy = VK_TRUE;
			anisotropy = min(8.0f, instance.physicalDevices[0].properties.limits.maxSamplerAnisotropy);
		}
		const(char)*[1] extensions = ["VK_KHR_swapchain"];
		device = Device(instance.physicalDevices[0], features, [], extensions[], array(createQueue(0, 1)));
		if (device.device is null) {
			writeln("cannot use the vulkan device");
			return false;
		}
		queue = &device.queues[0];
		allocator.device = &device;
		pool = device.createCommandPool(0, VkCommandPoolCreateFlagBits.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT);
		enum primary = VkCommandBufferLevel.VK_COMMAND_BUFFER_LEVEL_PRIMARY;
		setupCommands = pool.allocateCommandBuffer(primary);
		setupFence = device.createFence();
		foreach (ref s; slots) {
			s.commands = pool.allocateCommandBuffer(primary);
			s.fence = device.createFence();
			s.imageReady = Semaphore(device);
		}
		if (instance.physicalDevices[0].queueFamilyProperties[0].timestampValidBits > 0)
			tick = instance.physicalDevices[0].properties.limits.timestampPeriod;
		timers = QueryPool(device, VkQueryType.VK_QUERY_TYPE_TIMESTAMP, framesInFlight * 2, 0);
		surface = window.createVulkanSurface(instance);
		if (surface.surface is null || !instance.physicalDevices[0].surfaceSupported(surface.surface)) {
			writeln("the vulkan device cannot draw into the window");
			return false;
		}
		// the shaders do the gamma correction, so no srgb format
		auto formats = instance.physicalDevices[0].getSurfaceFormats(surface.surface);
		bool found = false;
		foreach (ref f; formats.t) found |= f.format == colorFormat;
		if (!found) colorFormat = VkFormat.VK_FORMAT_R8G8B8A8_UNORM;

		createRenderPasses();
		createSceneSets();
		loadTextures();
		loadShaders();
		loadFont();
		createShapeMeshes();
		createSwapchain(width, height);
		ready = true;
		return true;
	}

	// ---- setup ----

	private enum colorHdr = VkFormat.VK_FORMAT_R16G16B16A16_SFLOAT, depthFormat = VkFormat.VK_FORMAT_D32_SFLOAT;

	private void createRenderPasses() {
		enum keep = VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_LOAD, clear = VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_CLEAR, any = VkAttachmentLoadOp.VK_ATTACHMENT_LOAD_OP_DONT_CARE;
		enum store = VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_STORE, forget = VkAttachmentStoreOp.VK_ATTACHMENT_STORE_OP_DONT_CARE;
		enum undefined = VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, copied = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, read = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		enum depthLayout = VkImageLayout.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
		enum one = VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT;
		auto attachment(VkFormat format, VkAttachmentLoadOp load, VkAttachmentStoreOp end, VkImageLayout from, VkImageLayout to) {
			return VkAttachmentDescription(0, format, one, load, end, any, forget, from, to);
		}
		auto depthFirst = VkAttachmentReference(0, depthLayout), depthSecond = VkAttachmentReference(1, depthLayout);
		auto colorRef = VkAttachmentReference(0, VkImageLayout.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
		// The passes come after each other and nearly everything reads what was made before: all of it is waited for
		enum all = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		enum VkAccessFlags access = VkAccessFlagBits.VK_ACCESS_MEMORY_READ_BIT | VkAccessFlagBits.VK_ACCESS_MEMORY_WRITE_BIT;
		VkSubpassDependency[2] waits = [VkSubpassDependency(VK_SUBPASS_EXTERNAL, 0, all, all, access, access, 0), VkSubpassDependency(0, VK_SUBPASS_EXTERNAL, all, all, access, access, 0)];

		shadowPass = device.createRenderPass(array(attachment(depthFormat, keep, store, read, read)),
			array(subpassDescription([], [], [], &depthFirst, [])), waits[]);
		opaquePass = device.createRenderPass(array(attachment(colorHdr, any, store, undefined, copied), attachment(depthFormat, clear, store, undefined, copied)),
			array(subpassDescription([], array(colorRef), [], &depthSecond, [])), waits[]);
		waterPass = device.createRenderPass(array(attachment(colorHdr, keep, store, copied, read), attachment(depthFormat, keep, store, copied, read)),
			array(subpassDescription([], array(colorRef), [], &depthSecond, [])), waits[]);
		occlusionPass = device.createRenderPass(array(attachment(VkFormat.VK_FORMAT_R8_UNORM, any, store, undefined, read)),
			array(subpassDescription([], array(colorRef), [], null, [])), waits[]);
		temporalPass = device.createRenderPass(array(attachment(colorHdr, any, store, undefined, read)),
			array(subpassDescription([], array(colorRef), [], null, [])), waits[]);
		finalPass = device.createRenderPass(array(attachment(colorFormat, any, store, undefined, VkImageLayout.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR)),
			array(subpassDescription([], array(colorRef), [], null, [])), waits[]);
	}

	private void createTarget(ref Target t, VkFormat format, uint width, uint height, VkImageUsageFlags usage, uint levels = 1) {
		t.view.destroy();
		t.image.destroy();
		t.image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(width, height, 1), levels, 1,
			VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, usage, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		allocator.allocate(t.image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		t.view = ImageView(device, t.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, sameChannels(),
			VkImageSubresourceRange(format == depthFormat ? VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT : VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, levels, 0, 1));
	}

	// what the shaders of the scene read, see common.glsl, light.glsl, water.frag, final.frag
	private enum sampledImage = VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
	private void createSceneSets() {
		enum uniform = VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, storage = VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		enum VkSamplerAddressMode border = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
		Sampler sampler(VkFilter filter, bool compares, float levels = 0) {
			return Sampler(device, filter, filter, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_NEAREST, border, border, border, 0, VK_FALSE, 1,
				compares ? VK_TRUE : VK_FALSE, VkCompareOp.VK_COMPARE_OP_LESS_OR_EQUAL, 0, levels, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);
		}
		smooth = sampler(VkFilter.VK_FILTER_LINEAR, false);
		compare = sampler(VkFilter.VK_FILTER_LINEAR, true);
		mipped = sampler(VkFilter.VK_FILTER_LINEAR, false, glowLevels);
		VkDescriptorSetLayoutBinding[15] bindings;
		foreach (uint i, ref b; bindings) b = VkDescriptorSetLayoutBinding(i, i == 0 ? uniform : i == 1 ? storage : sampledImage, 1, sceneStages, null);
		sceneSetLayout = device.createDescriptorSetLayout(bindings[]);
		scenePool = device.createDescriptorPool(0, framesInFlight, array(VkDescriptorPoolSize(uniform, framesInFlight), VkDescriptorPoolSize(storage, framesInFlight), VkDescriptorPoolSize(sampledImage, framesInFlight * 13)));
		foreach (ref s; slots) {
			VkDescriptorSetAllocateInfo info;
			info.sType = VkStructureType.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
			info.descriptorPool = scenePool.descriptorPool;
			info.descriptorSetCount = 1;
			VkDescriptorSetLayout layout = sceneSetLayout.descriptorSetLayout;
			info.pSetLayouts = &layout;
			vkAllocateDescriptorSets(device.device, &info, &s.set);
			ensure(s.frameData, FrameData.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
			writeBuffer(s, 0, uniform, s.frameData.buffer.buffer);
		}
		createTarget(shadowMap, depthFormat, shadowSize * cascades, shadowSize, VkImageUsageFlagBits.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT);
		shadowBuffer = shadowPass.createFramebuffer(array(shadowMap.view.imageView), shadowSize * cascades, shadowSize, 1);
		foreach (ref s; slots) writeImage(s, 2, compare.sampler, shadowMap.view.imageView);
	}

	// the photos of the materials, and an empty image for the distances of the terrain
	private void loadTextures() {
		enum uint layers = textureNames.length;
		enum color = VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT;
		enum undefined = VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, source = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
		enum destination = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, read = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		enum transfer = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, everything = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		enum written = VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, copied = VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT;
		enum sampled = VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT, to = VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT, from = VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
		enum VkSamplerAddressMode repeat = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_REPEAT, border = VkSamplerAddressMode.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
		enum linear = VkFilter.VK_FILTER_LINEAR, near = VkFilter.VK_FILTER_NEAREST;
		photo = Sampler(device, linear, linear, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_LINEAR, repeat, repeat, repeat, 0, anisotropy > 1 ? VK_TRUE : VK_FALSE, anisotropy,
			VK_FALSE, VkCompareOp.VK_COMPARE_OP_ALWAYS, 0, textureLevels, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);
		nearest = Sampler(device, near, near, VkSamplerMipmapMode.VK_SAMPLER_MIPMAP_MODE_NEAREST, border, border, border, 0, VK_FALSE, 1,
			VK_FALSE, VkCompareOp.VK_COMPARE_OP_ALWAYS, 0, 0, VkBorderColor.VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE, VK_FALSE);

		enum size_t layerSize = textureSize * textureSize * 4;
		AllocatedResource!Buffer staging;
		createBuffer(staging, layerSize * layers * 2, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
		ubyte* pixels = cast(ubyte*)map(staging, 0, layerSize * layers * 2);
		static foreach (i, name; textureNames) {{
			enum string colorFile = import(name ~ "_c.jpg"), normalFile = import(name ~ "_n.jpg"), restFile = import(name ~ "_m.jpg");
			auto c = Png(colorFile), n = Png(normalFile), m = Png(restFile);
			assert(c.content !is null && n.content !is null && m.content !is null && c.byteCount == 3 && n.byteCount == 3 && m.byteCount == 3, "a texture cannot be read");
			assert(c.width == textureSize && c.height == textureSize && n.width == textureSize && n.height == textureSize && m.width == textureSize && m.height == textureSize, "a texture has the wrong size");
			ubyte* a = pixels + i * layerSize, b = a + layers * layerSize;
			foreach (k; 0 .. textureSize * textureSize) {
				a[k * 4] = c.content[k * 3];
				a[k * 4 + 1] = c.content[k * 3 + 1];
				a[k * 4 + 2] = c.content[k * 3 + 2];
				a[k * 4 + 3] = m.content[k * 3 + 2]; // height or opacity
				b[k * 4] = n.content[k * 3];
				b[k * 4 + 1] = n.content[k * 3 + 1];
				b[k * 4 + 2] = m.content[k * 3 + 1]; // roughness
				b[k * 4 + 3] = m.content[k * 3]; // ambient occlusion
			}
		}}
		memoryOf(staging).unmap();
		setupCommands.begin();
		foreach (k; 0 .. 2) {
			Target* t = k == 0 ? &colorMaps : &surfaceMaps;
			VkFormat format = k == 0 ? VkFormat.VK_FORMAT_R8G8B8A8_SRGB : VkFormat.VK_FORMAT_R8G8B8A8_UNORM;
			t.image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(textureSize, textureSize, 1), textureLevels, layers,
				VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, sampled | to | from, undefined));
			allocator.allocate(t.image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
			t.view = ImageView(device, t.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D_ARRAY, format, sameChannels(), VkImageSubresourceRange(color, 0, textureLevels, 0, layers));
			setupCommands.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, transfer, 0, [], [], array(
				imageMemoryBarrier(0, written, undefined, destination, t.image.image, VkImageSubresourceRange(color, 0, textureLevels, 0, layers))));
			setupCommands.copyBufferToImage(staging, t.image, destination, k * layers * layerSize, textureSize, textureSize,
				VkImageSubresourceLayers(color, 0, 0, layers), VkOffset3D(0, 0, 0), VkExtent3D(textureSize, textureSize, 1));
			foreach (uint level; 1 .. textureLevels) {
				setupCommands.pipelineBarrier(transfer, transfer, 0, [], [], array(imageMemoryBarrier(written, copied, destination, source, t.image.image, VkImageSubresourceRange(color, level - 1, 1, 0, layers))));
				int large = textureSize >> (level - 1), small = textureSize >> level;
				VkOffset3D[2] a = [VkOffset3D(0, 0, 0), VkOffset3D(large, large, 1)], b = [VkOffset3D(0, 0, 0), VkOffset3D(small, small, 1)];
				setupCommands.blitImage(t.image, t.image, source, destination, VkImageSubresourceLayers(color, level - 1, 0, layers), a, VkImageSubresourceLayers(color, level, 0, layers), b, linear);
			}
			setupCommands.pipelineBarrier(transfer, everything, 0, [], [], array(
				imageMemoryBarrier(copied, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, source, read, t.image.image, VkImageSubresourceRange(color, 0, textureLevels - 1, 0, layers)),
				imageMemoryBarrier(written, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT, destination, read, t.image.image, VkImageSubresourceRange(color, textureLevels - 1, 1, 0, layers))));
			foreach (ref s; slots) writeImage(s, 9 + k, photo.sampler, t.view.imageView);
		}
		setupCommands.end();
		queue.submit(array(setupCommands.commandBuffer), [], [], 0, setupFence);
		setupFence.wait();
		setupFence.reset();
		setupCommands.reset();
		staging.destroy();

		enum distances = VkFormat.VK_FORMAT_R32_SFLOAT;
		field.image = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_3D, distances, VkExtent3D(sizeY, sizeX, sizeZ), 1, 1,
			VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL, sampled | to, undefined));
		allocator.allocate(field.image, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		field.view = ImageView(device, field.image, VkImageViewType.VK_IMAGE_VIEW_TYPE_3D, distances, sameChannels(), wholeImage(color));
		foreach (ref s; slots) writeImage(s, 11, nearest.sampler, shadowMap.view.imageView);
		foreach (ref s; slots) writeImage(s, 8, nearest.sampler, field.view.imageView);
	}

	// copies the changed distances into the buffer of the slot
	private void uploadField(ref FrameSlot s, ref Scene scene) {
		s.fieldCopies.clear();
		if (scene.fieldChanges is null || scene.fieldChanges.length == 0) return;
		size_t size = 0;
		foreach (ref b; scene.fieldChanges.opSlice()) size += cast(size_t)(b.x1 - b.x0) * (b.y1 - b.y0) * (b.z1 - b.z0) * float.sizeof;
		ensure(s.field, size, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
		ubyte* to = cast(ubyte*)map(s.field.buffer, 0, size);
		size_t at = 0;
		foreach (ref b; scene.fieldChanges.opSlice()) {
			VkBufferImageCopy c;
			c.bufferOffset = at;
			c.imageSubresource = VkImageSubresourceLayers(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1);
			c.imageOffset = VkOffset3D(b.y0, b.x0, b.z0);
			c.imageExtent = VkExtent3D(b.y1 - b.y0, b.x1 - b.x0, b.z1 - b.z0);
			s.fieldCopies.put(c);
			size_t line = (b.y1 - b.y0) * float.sizeof;
			foreach (z; b.z0 .. b.z1) foreach (x; b.x0 .. b.x1) {
				memcpy(to + at, scene.field + nodeIndex(x, b.y0, z), line);
				at += line;
			}
		}
		memoryOf(s.field.buffer).unmap();
		scene.fieldChanges.clear();
	}
	private void recordField(ref FrameSlot s) {
		if (s.fieldCopies.length == 0) return;
		enum read = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, destination = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
		enum transfer = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, everything = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		auto whole = wholeImage(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT);
		s.commands.pipelineBarrier(everything, transfer, 0, [], [], array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT,
			fieldBegun ? read : VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, destination, field.image.image, whole)));
		s.commands.copyBufferToImage(s.field.buffer, field.image, destination, s.fieldCopies[]);
		s.commands.pipelineBarrier(transfer, everything, 0, [], [], array(imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT,
			destination, read, field.image.image, whole)));
		fieldBegun = true;
	}

	private void writeBuffer(ref FrameSlot s, uint binding, VkDescriptorType type, VkBuffer buffer) {
		VkDescriptorBufferInfo info = VkDescriptorBufferInfo(buffer, 0, VK_WHOLE_SIZE);
		VkWriteDescriptorSet w;
		w.sType = VkStructureType.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w.dstSet = s.set;
		w.dstBinding = binding;
		w.descriptorCount = 1;
		w.descriptorType = type;
		w.pBufferInfo = &info;
		vkUpdateDescriptorSets(device.device, 1, &w, 0, null);
	}
	private void writeImage(ref FrameSlot s, uint binding, VkSampler sampler, VkImageView view) {
		VkDescriptorImageInfo info = VkDescriptorImageInfo(sampler, view, VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
		VkWriteDescriptorSet w;
		w.sType = VkStructureType.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w.dstSet = s.set;
		w.dstBinding = binding;
		w.descriptorCount = 1;
		w.descriptorType = sampledImage;
		w.pImageInfo = &info;
		vkUpdateDescriptorSets(device.device, 1, &w, 0, null);
	}

	private void loadShaders() {
		static foreach (name; ["solidVert", "solidFrag", "terrainVert", "terrainFrag", "shadowVert", "grassVert", "grassFrag", "waterVert", "surfaceVert", "waterFrag",
			"spriteVert", "spriteFrag", "skyVert", "skyFrag", "finalVert", "finalFrag", "displayVert", "temporalFrag", "hudVert", "hudFrag", "occlusionFrag", "shadeFrag", "raysFrag", "leavesVert", "leavesFrag", "leafShadowVert"])
			mixin("{ enum string code = import(\"" ~ name[0 .. $ - 4] ~ (name[$ - 1] == 't' ? "_vert" : "_frag") ~ ".spv\"); " ~ name ~ " = device.createShader(code); }");
		if (canDivide) {
			enum string control = import("terrain_tesc.spv"), evaluation = import("terrain_tese.spv");
			terrainTesc = device.createShader(control);
			terrainTese = device.createShader(evaluation);
		}
		sceneLayout = device.createPipelineLayout(array(sceneSetLayout), array(VkPushConstantRange(cascadeStages, 0, int.sizeof)));
		hudSetLayout = device.createDescriptorSetLayout(array(
			VkDescriptorSetLayoutBinding(0, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1, VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT, null)
		));
		hudPool = device.createDescriptorPool(0, 1, array(VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1)));
		hudSet = hudPool.allocateSet(hudSetLayout);
		hudLayout = device.createPipelineLayout(array(hudSetLayout), array(VkPushConstantRange(VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, float.sizeof * 2)));
	}
	private VkShaderStageFlags cascadeStages = VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT;
	private VkShaderStageFlags sceneStages = VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT | VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;

	private static VkComponentMapping sameChannels() {
		enum same = VkComponentSwizzle.VK_COMPONENT_SWIZZLE_IDENTITY;
		return VkComponentMapping(same, same, same, same);
	}
	private static VkImageSubresourceRange wholeImage(VkImageAspectFlags aspect) { return VkImageSubresourceRange(aspect, 0, 1, 0, 1); }

	// the bitmap font stays in the general layout, the fragment shader reads it as a storage image
	private void loadFont() {
		enum string file = import("free_pixel_regular_16test.PNG");
		auto png = Png(file);
		assert(png.content !is null && png.byteCount == 4, "the font texture must be an rgba png");
		size_t size = png.width * png.height * 4;
		AllocatedResource!Buffer staging;
		createBuffer(staging, size, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
		write(staging, 0, png.content, size);
		enum format = VkFormat.VK_FORMAT_R8G8B8A8_UNORM;
		enum color = VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT;
		fontImage = AllocatedResource!Image(device.createImage(0, VkImageType.VK_IMAGE_TYPE_2D, format, VkExtent3D(png.width, png.height, 1), 1, 1,
			VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, VkImageTiling.VK_IMAGE_TILING_OPTIMAL,
			VkImageUsageFlagBits.VK_IMAGE_USAGE_STORAGE_BIT | VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED));
		allocator.allocate(fontImage, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
		setupCommands.begin();
		setupCommands.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, 0, [], [],
			array(imageMemoryBarrier(0, VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, fontImage.image, wholeImage(color))));
		setupCommands.copyBufferToImage(staging, fontImage, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL, 0, png.width, png.height,
			VkImageSubresourceLayers(color, 0, 0, 1), VkOffset3D(0, 0, 0), VkExtent3D(png.width, png.height, 1));
		setupCommands.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT)), [], []);
		setupCommands.end();
		queue.submit(array(setupCommands.commandBuffer), [], [], 0, setupFence);
		setupFence.wait();
		setupFence.reset();
		setupCommands.reset();
		staging.destroy();
		fontView = ImageView(device, fontImage, VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, format, sameChannels(), wholeImage(color));
		VkSampler noSampler = null;
		hudSet.write(array!VkWriteDescriptorSet(
			WriteDescriptorSet(0, 0, 1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, noSampler, fontView, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL)
		));
	}

	// a cylinder, thinner at the upper end
	private static void tube(ref Mesh m, int sides, int rings, float taper) {
		foreach (i; 0 .. sides + 1) foreach (k; 0 .. rings + 1) {
			float a = 2 * pi * i / sides, h = cast(float)k / rings, r = 1 + (taper - 1) * h;
			m.vertices.put(Vertex(Vec3(cosf(a) * r, h * 2 - 1, sinf(a) * r), normalize(Vec3(cosf(a), 0.02f * (1 - taper), sinf(a))), 0xffffffff));
		}
		foreach (uint i; 0 .. sides) foreach (uint k; 0 .. rings) {
			uint a = i * (rings + 1) + k, b = a + rings + 1;
			uint[6] corners = [a, a + 1, b + 1, a, b + 1, b];
			foreach (c; corners) m.indices.put(c);
		}
		foreach (k; 0 .. 2) {
			uint first = m.vertices.length;
			foreach (i; 0 .. sides) {
				float a = 2 * pi * i / sides, r = k ? taper : 1;
				m.vertices.put(Vertex(Vec3(cosf(a) * r, k * 2 - 1, sinf(a) * r), Vec3(0, k * 2 - 1, 0), 0xffffffff));
			}
			foreach (uint i; 2 .. sides) {
				m.indices.put(first);
				m.indices.put(first + (k ? i : i - 1));
				m.indices.put(first + (k ? i - 1 : i));
			}
		}
	}

	private void createShapeMeshes() {
		Mesh m;
		foreach (kind; 0 .. ShapeKind.max + 1) {
			m.clear();
			if (kind == ShapeKind.ball) {
				enum int rings = 16, sides = 24;
				foreach (i; 0 .. rings + 1) foreach (j; 0 .. sides + 1) {
					float a = pi * i / rings, b = 2 * pi * j / sides;
					Vec3 n = Vec3(sinf(a) * cosf(b), cosf(a), sinf(a) * sinf(b));
					m.vertices.put(Vertex(n, n, j / 4 & 1 ? 0xffffffff : 0xffc8c8c8)); // stripes show how it turns
				}
				foreach (i; 0 .. rings) foreach (j; 0 .. sides) {
					uint k = i * (sides + 1) + j;
					uint[6] corners = [k, k + 1, k + sides + 2, k, k + sides + 2, k + sides + 1];
					foreach (c; corners) m.indices.put(c);
				}
			} else if (kind == ShapeKind.cylinder) {
				tube(m, 40, 1, 1); // rounder than the one that collides
			} else {
				const(Hull)* h = &unitHulls[kind];
				foreach (f; 0 .. h.faceCount) {
					uint first = m.vertices.length;
					foreach (k; 0 .. h.faceSizes[f]) {
						Vec3 v = h.vertices[h.faces[f][k]], n = h.normals[f];
						m.vertices.put(Vertex(v, n, 0xffffffff));
					}
					foreach (k; 2 .. h.faceSizes[f]) {
						m.indices.put(first);
						m.indices.put(first + k - 1);
						m.indices.put(first + k);
					}
				}
			}
			shapeMeshes[kind] = createMesh(m);
		}
		// a piece of a trunk, thinner at the upper end
		m.clear();
		tube(m, 20, 8, taper); // (with enough points for the roots, see wood.glsl)
		trunk = createMesh(m);
		// only the indices are used, see surface.vert
		m.clear();
		foreach (i; 0 .. (patchCells + 1) * (patchCells + 1)) m.vertices.put(Vertex.init);
		foreach (z; 0 .. patchCells) foreach (x; 0 .. patchCells) {
			uint a = z * (patchCells + 1) + x, b = a + patchCells + 1;
			// (the diagonals point into the corners of the next larger grid)
			uint[6] corners = (x + z) & 1 ? [a, b, a + 1, a + 1, b, b + 1] : [a, b, b + 1, a, b + 1, a + 1];
			foreach (c; corners) m.indices.put(c);
		}
		patch = createMesh(m);
		m.vertices.free();
		m.indices.free();
	}

	void resize(int width, int height) {
		if (width <= 0 || height <= 0) return;
		vkDeviceWaitIdle(device.device);
		createSwapchain(width, height);
	}

	private void createSwapchain(int width, int height) {
		auto can = instance.physicalDevices[0].getSurfaceCapabilities(surface);
		needsResize = false;
		if (can.maxImageExtent.width == 0 || can.maxImageExtent.height == 0) {
			needsResize = true; // minimized
			return;
		}
		framebuffers.resize(0);
		renderDone.resize(0);
		views.resize(0);
		foreach (ref p; pipelines) p.destroy();
		opaqueBuffer.destroy();
		occlusionBuffer.destroy();
		foreach (ref b; joinedBuffers) b.destroy();
		joinedBegun = havePast = false;
		waterBuffer.destroy();
		extent.width = min(max(width, cast(int)can.minImageExtent.width), cast(int)min(can.maxImageExtent.width, 16384));
		extent.height = min(max(height, cast(int)can.minImageExtent.height), cast(int)min(can.maxImageExtent.height, 16384));
		uint count = can.minImageCount < 3 ? 3 : can.minImageCount;
		if (can.maxImageCount != 0 && count > can.maxImageCount) count = can.maxImageCount;
		auto old = swapchain.swapchain;
		swapchain.swapchain = null;
		swapchain = device.createSwapchain(surface, count, colorFormat, VkColorSpaceKHR.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR, extent, 1,
			VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | (can.supportedUsageFlags & VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_SRC_BIT),
			VkSharingMode.VK_SHARING_MODE_EXCLUSIVE, [], can.currentTransform,
			VkCompositeAlphaFlagBitsKHR.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, VkPresentModeKHR.VK_PRESENT_MODE_FIFO_KHR, true, old);
		if (old !is null) vkDestroySwapchainKHR(device.device, old, null);

		enum attachment = VkImageUsageFlagBits.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, depthAttachment = VkImageUsageFlagBits.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
		enum sampled = VkImageUsageFlagBits.VK_IMAGE_USAGE_SAMPLED_BIT, source = VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_SRC_BIT, destination = VkImageUsageFlagBits.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
		createTarget(color, colorHdr, extent.width, extent.height, attachment | sampled | source);
		createTarget(depth, depthFormat, extent.width, extent.height, depthAttachment | source | sampled);
		foreach (i, ref t; joined) {
			createTarget(t, colorHdr, extent.width, extent.height, attachment | sampled | source);
			joinedBuffers[i] = temporalPass.createFramebuffer(array(t.view.imageView), extent.width, extent.height, 1);
		}
		createTarget(colorCopy, colorHdr, extent.width, extent.height, sampled | destination);
		createTarget(depthCopy, depthFormat, extent.width, extent.height, sampled | destination);
		createTarget(occlusion, VkFormat.VK_FORMAT_R8_UNORM, (extent.width + 1) / 2, (extent.height + 1) / 2, attachment | sampled);
		createTarget(glow, colorHdr, max(extent.width / 2, 64), max(extent.height / 2, 64), sampled | source | destination, glowLevels);
		occlusionBuffer = occlusionPass.createFramebuffer(array(occlusion.view.imageView), (extent.width + 1) / 2, (extent.height + 1) / 2, 1);
		opaqueBuffer = opaquePass.createFramebuffer(array(color.view.imageView, depth.view.imageView), extent.width, extent.height, 1);
		waterBuffer = waterPass.createFramebuffer(array(color.view.imageView, depth.view.imageView), extent.width, extent.height, 1);
		foreach (i, ref s; slots) {
			writeImage(s, 12, smooth.sampler, joined[1 - i].view.imageView);
			writeImage(s, 13, smooth.sampler, joined[i].view.imageView);
			writeImage(s, 14, smooth.sampler, depth.view.imageView);
			writeImage(s, 3, smooth.sampler, colorCopy.view.imageView);
			writeImage(s, 4, smooth.sampler, depthCopy.view.imageView);
			writeImage(s, 5, smooth.sampler, color.view.imageView);
			writeImage(s, 6, smooth.sampler, occlusion.view.imageView);
			writeImage(s, 7, mipped.sampler, glow.view.imageView);
		}
		size_t images = swapchain.images.length;
		views.resize(images);
		renderDone.resize(images);
		framebuffers.resize(images);
		foreach (i; 0 .. images) {
			views[i] = ImageView(device, swapchain.images[i], VkImageViewType.VK_IMAGE_VIEW_TYPE_2D, colorFormat, sameChannels(), wholeImage(VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT));
			renderDone[i] = Semaphore(device);
			framebuffers[i] = finalPass.createFramebuffer(array(views[i].imageView), extent.width, extent.height, 1);
		}
		createPipelines();
	}

	private void createPipelines() {
		enum vertexStage = VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, fragmentStage = VkShaderStageFlagBits.VK_SHADER_STAGE_FRAGMENT_BIT;
		enum float3 = VkFormat.VK_FORMAT_R32G32B32_SFLOAT, float4 = VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT;
		auto stage(VkShaderStageFlagBits which, ref Shader shader) { return shaderStageInfo(which, shader, "main", [], 0, null); }
		auto solidV = stage(vertexStage, solidVert), solidF = stage(fragmentStage, solidFrag), terrainV = stage(vertexStage, terrainVert), terrainF = stage(fragmentStage, terrainFrag);
		auto shadowV = stage(vertexStage, shadowVert), grassV = stage(vertexStage, grassVert), grassF = stage(fragmentStage, grassFrag);
		auto waterV = stage(vertexStage, waterVert), surfaceV = stage(vertexStage, surfaceVert), waterF = stage(fragmentStage, waterFrag), spriteV = stage(vertexStage, spriteVert), spriteF = stage(fragmentStage, spriteFrag);
		auto skyV = stage(vertexStage, skyVert), skyF = stage(fragmentStage, skyFrag), finalV = stage(vertexStage, finalVert), finalF = stage(fragmentStage, finalFrag), displayV = stage(vertexStage, displayVert), temporalF = stage(fragmentStage, temporalFrag);
		auto leavesV = stage(vertexStage, leavesVert), leavesF = stage(fragmentStage, leavesFrag), leafShadowV = stage(vertexStage, leafShadowVert);
		auto occlusionF = stage(fragmentStage, occlusionFrag), shadeF = stage(fragmentStage, shadeFrag), raysF = stage(fragmentStage, raysFrag);
		auto hudV = stage(vertexStage, hudVert), hudF = stage(fragmentStage, hudFrag);

		VkVertexInputBindingDescription[2] sceneBindings = [
			VkVertexInputBindingDescription(0, Vertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX),
			VkVertexInputBindingDescription(1, Instance3D.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE)];
		VkVertexInputAttributeDescription[7] sceneAttributes = [
			VkVertexInputAttributeDescription(0, 0, float3, 0),
			VkVertexInputAttributeDescription(1, 0, float3, 12),
			VkVertexInputAttributeDescription(2, 0, VkFormat.VK_FORMAT_R8G8B8A8_UNORM, 24),
			VkVertexInputAttributeDescription(3, 1, float4, 0),
			VkVertexInputAttributeDescription(4, 1, float4, 16),
			VkVertexInputAttributeDescription(5, 1, float4, 32),
			VkVertexInputAttributeDescription(6, 1, float4, 48)];
		VkVertexInputBindingDescription[1] hudBindings = [VkVertexInputBindingDescription(0, HudVertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX)];
		VkVertexInputAttributeDescription[2] hudAttributes = [VkVertexInputAttributeDescription(0, 0, float4, 0), VkVertexInputAttributeDescription(1, 0, float4, 16)];
		VkVertexInputBindingDescription[1] tuftBindings = [VkVertexInputBindingDescription(0, Tuft.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE)];
		VkVertexInputAttributeDescription[2] tuftAttributes = [VkVertexInputAttributeDescription(0, 0, float3, 0), VkVertexInputAttributeDescription(1, 0, VkFormat.VK_FORMAT_R32_UINT, 12)];
		VkVertexInputBindingDescription[1] spriteBindings = [VkVertexInputBindingDescription(0, Sprite.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE)];
		VkVertexInputAttributeDescription[3] spriteAttributes = [VkVertexInputAttributeDescription(0, 0, float4, 0), VkVertexInputAttributeDescription(1, 0, float4, 16), VkVertexInputAttributeDescription(2, 0, float4, 32)];
		VkVertexInputBindingDescription[1] patchBindings = [VkVertexInputBindingDescription(0, WaterPatch.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE)];
		VkVertexInputAttributeDescription[1] patchAttributes = [VkVertexInputAttributeDescription(0, 0, float4, 0)];
		auto patchInput = vertexInputState(patchBindings[], patchAttributes[]);
		auto tuftInput = vertexInputState(tuftBindings[], tuftAttributes[]);
		auto spriteInput = vertexInputState(spriteBindings[], spriteAttributes[]);
		VkVertexInputBindingDescription[1] leafBindings = [VkVertexInputBindingDescription(0, Instance3D.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE)];
		VkVertexInputAttributeDescription[4] leafAttributes;
		foreach (uint i, ref a; leafAttributes) a = VkVertexInputAttributeDescription(i, 0, float4, i * 16);
		auto leafInput = vertexInputState(leafBindings[], leafAttributes[]);
		auto sceneInput = vertexInputState(sceneBindings[], sceneAttributes[]);
		auto terrainInput = vertexInputState(sceneBindings[0 .. 1], sceneAttributes[0 .. 3]);
		auto hudInput = vertexInputState(hudBindings[], hudAttributes[]);
		auto noInput = vertexInputState([], []);

		auto assembly = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST, false);
		auto viewport = VkViewport(0.0f, 0.0f, extent.width, extent.height, 0.0f, 1.0f);
		auto scissor = VkRect2D(VkOffset2D(0, 0), extent);
		auto viewports = viewportState(array(viewport), array(scissor));
		// (the scene and the shadows set them while drawing)
		auto shadowViewport = VkViewport(0.0f, 0.0f, shadowSize, shadowSize, 0.0f, 1.0f);
		auto shadowScissor = VkRect2D(VkOffset2D(0, 0), VkExtent2D(shadowSize, shadowSize));
		auto shadowViewports = viewportState(array(shadowViewport), array(shadowScissor));
		VkDynamicState[2] changing = [VkDynamicState.VK_DYNAMIC_STATE_VIEWPORT, VkDynamicState.VK_DYNAMIC_STATE_SCISSOR];
		auto dynamic = dynamicState(changing[]);
		auto raster(VkCullModeFlags cull) {
			return rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, cull, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, false, 0, 0, 0, 1);
		}
		auto culled = raster(VkCullModeFlagBits.VK_CULL_MODE_BACK_BIT), bothSides = raster(VkCullModeFlagBits.VK_CULL_MODE_NONE);
		auto shifted = rasterizationState(false, false, VkPolygonMode.VK_POLYGON_MODE_FILL, VkCullModeFlagBits.VK_CULL_MODE_NONE, VkFrontFace.VK_FRONT_FACE_COUNTER_CLOCKWISE, true, 1.5f, 0, 1.8f, 1);
		auto samples = multisampleState(VkSampleCountFlagBits.VK_SAMPLE_COUNT_1_BIT, false, 0, [], false, false);
		VkPipelineColorBlendAttachmentState replace;
		replace.blendEnable = VK_FALSE;
		replace.colorWriteMask = 0xf;
		VkPipelineColorBlendAttachmentState over = replace;
		over.blendEnable = VK_TRUE;
		over.srcColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_SRC_ALPHA;
		over.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
		over.colorBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		VkPipelineColorBlendAttachmentState times = over;
		times.srcColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		times.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_SRC_COLOR;
		VkPipelineColorBlendAttachmentState plus = over;
		plus.srcColorBlendFactor = plus.dstColorBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		plus.dstAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		over.srcAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ONE;
		over.dstAlphaBlendFactor = VkBlendFactor.VK_BLEND_FACTOR_ZERO;
		over.alphaBlendOp = VkBlendOp.VK_BLEND_OP_ADD;
		auto opaque = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(replace), [0.0, 0.0, 0.0, 0.0]);
		auto blended = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(over), [0.0, 0.0, 0.0, 0.0]);
		auto multiplied = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(times), [0.0, 0.0, 0.0, 0.0]);
		auto added = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, array(plus), [0.0, 0.0, 0.0, 0.0]);
		// the depth is reversed: 1 is near
		auto depth(bool test, bool write) {
			return depthStencilState(test, write, VkCompareOp.VK_COMPARE_OP_GREATER_OR_EQUAL, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		}
		auto towardsSun = depthStencilState(true, true, VkCompareOp.VK_COMPARE_OP_LESS_OR_EQUAL, false, false, VkStencilOpState(), VkStencilOpState(), 0.0, 1.0);
		auto noDepth = depth(false, false), readDepth = depth(true, false), fullDepth = depth(true, true);

		auto noColor = colorBlendState(false, VkLogicOp.VK_LOGIC_OP_COPY, [], [0.0, 0.0, 0.0, 0.0]);

		pipelines[Pipeline.shadow] = shadowPass.createGraphicsPipeline(shadowV, sceneInput, assembly, shadowViewports, shifted, samples, noColor, towardsSun, dynamic, sceneLayout);
		if (canDivide) {
			auto control = stage(VkShaderStageFlagBits.VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT, terrainTesc), evaluation = stage(VkShaderStageFlagBits.VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT, terrainTese);
			auto triangles = tessellationState(3);
			auto patches = inputAssemblyState(VkPrimitiveTopology.VK_PRIMITIVE_TOPOLOGY_PATCH_LIST, false);
			pipelines[Pipeline.dividedTerrain] = opaquePass.createGraphicsPipeline(terrainV, control, evaluation, terrainF, terrainInput, patches, triangles, viewports, culled, samples, opaque, fullDepth, dynamic, sceneLayout);
			pipelines[Pipeline.dividedShadow] = shadowPass.createGraphicsPipeline(terrainV, control, evaluation, terrainInput, patches, triangles, shadowViewports, shifted, samples, noColor, towardsSun, dynamic, sceneLayout);
		}
		pipelines[Pipeline.sky] = opaquePass.createGraphicsPipeline(skyV, skyF, noInput, assembly, viewports, bothSides, samples, opaque, noDepth, dynamic, sceneLayout);
		pipelines[Pipeline.terrain] = opaquePass.createGraphicsPipeline(terrainV, terrainF, terrainInput, assembly, viewports, culled, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.solid] = opaquePass.createGraphicsPipeline(solidV, solidF, sceneInput, assembly, viewports, culled, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.grass] = opaquePass.createGraphicsPipeline(grassV, grassF, tuftInput, assembly, viewports, bothSides, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.leaves] = opaquePass.createGraphicsPipeline(leavesV, leavesF, leafInput, assembly, viewports, bothSides, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.leafShadow] = shadowPass.createGraphicsPipeline(leafShadowV, leafInput, assembly, shadowViewports, shifted, samples, noColor, towardsSun, dynamic, sceneLayout);
		pipelines[Pipeline.ghost] = waterPass.createGraphicsPipeline(solidV, solidF, sceneInput, assembly, viewports, culled, samples, blended, readDepth, dynamic, sceneLayout);
		pipelines[Pipeline.water] = waterPass.createGraphicsPipeline(waterV, waterF, sceneInput, assembly, viewports, bothSides, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.surface] = waterPass.createGraphicsPipeline(surfaceV, waterF, patchInput, assembly, viewports, bothSides, samples, opaque, fullDepth, dynamic, sceneLayout);
		pipelines[Pipeline.sprite] = waterPass.createGraphicsPipeline(spriteV, spriteF, spriteInput, assembly, viewports, bothSides, samples, blended, readDepth, dynamic, sceneLayout);
		pipelines[Pipeline.occlusion] = occlusionPass.createGraphicsPipeline(finalV, occlusionF, noInput, assembly, viewports, bothSides, samples, opaque, dynamic, sceneLayout);
		pipelines[Pipeline.shade] = waterPass.createGraphicsPipeline(finalV, shadeF, noInput, assembly, viewports, bothSides, samples, multiplied, noDepth, dynamic, sceneLayout);
		pipelines[Pipeline.rays] = waterPass.createGraphicsPipeline(finalV, raysF, noInput, assembly, viewports, bothSides, samples, added, noDepth, dynamic, sceneLayout);
		pipelines[Pipeline.temporal] = temporalPass.createGraphicsPipeline(finalV, temporalF, noInput, assembly, viewports, bothSides, samples, opaque, dynamic, sceneLayout);
		pipelines[Pipeline.final_] = finalPass.createGraphicsPipeline(displayV, finalF, noInput, assembly, viewports, bothSides, samples, opaque, sceneLayout);
		pipelines[Pipeline.hud] = finalPass.createGraphicsPipeline(hudV, hudF, hudInput, assembly, viewports, bothSides, samples, blended, hudLayout);
	}

	// ---- memory ----

	private void createBuffer(ref AllocatedResource!Buffer buffer, size_t size, VkBufferUsageFlags usage) {
		buffer = AllocatedResource!Buffer(device.createBuffer(0, size, usage));
		allocator.allocate(buffer, VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	}
	private void* map(ref AllocatedResource!Buffer buffer, size_t offset, size_t size) {
		return memoryOf(buffer).map(buffer.allocatedMemory.allocation.offset + offset, size);
	}
	private static Memory* memoryOf(ref AllocatedResource!Buffer buffer) { return &cast(Memory)buffer.allocatedMemory.allocatorList.memory; }
	private void write(ref AllocatedResource!Buffer buffer, size_t offset, const(void)* data, size_t size) {
		if (size == 0) return;
		memcpy(map(buffer, offset, size), data, size);
		memoryOf(buffer).unmap();
	}
	// only for buffers of the current slot, the gpu does not use them
	private void ensure(ref DynamicBuffer b, size_t size, VkBufferUsageFlags usage) {
		if (b.capacity >= size) return;
		b.capacity = size + size / 2 + 4096;
		b.buffer.destroy();
		createBuffer(b.buffer, b.capacity, usage);
	}

	private GpuMesh* createMesh(ref Mesh mesh) {
		if (mesh.indices.length == 0) return null;
		GpuMesh* m = cast(GpuMesh*)malloc(GpuMesh.sizeof);
		emplace(m);
		m.indexCount = mesh.indices.length;
		m.indexOffset = mesh.vertices.length * Vertex.sizeof;
		m.tuftOffset = m.indexOffset + m.indexCount * uint.sizeof;
		m.tuftCount = mesh.tufts.length;
		createBuffer(m.buffer, m.tuftOffset + m.tuftCount * Tuft.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_INDEX_BUFFER_BIT);
		write(m.buffer, 0, mesh.vertices.data, m.indexOffset);
		write(m.buffer, m.indexOffset, mesh.indices.data, m.indexCount * uint.sizeof);
		write(m.buffer, m.tuftOffset, mesh.tufts.data, m.tuftCount * Tuft.sizeof);
		Vec3 low = mesh.vertices[0].position, high = low;
		foreach (ref v; mesh.vertices[]) {
			low = Vec3(min(low.x, v.position.x), min(low.y, v.position.y), min(low.z, v.position.z));
			high = Vec3(max(high.x, v.position.x), max(high.y, v.position.y), max(high.z, v.position.z));
		}
		m.center = (low + high) * 0.5f;
		m.radius = (high - low).length * 0.5f;
		return m;
	}
	private static void destroyMesh(GpuMesh* m) {
		if (m is null) return;
		(*m).destroy();
		free(m);
	}

	// replaces the mesh of a part of the terrain
	void setChunk(int index, ref Mesh mesh) {
		while (chunks.length <= index) chunks.put(null);
		if (chunks[index] !is null) slots[frame % framesInFlight].garbage.put(chunks[index]);
		chunks[index] = createMesh(mesh);
	}
	private void sweep(ref FrameSlot s) {
		foreach (m; s.garbage[]) destroyMesh(m);
		s.garbage.clear();
	}

	// ---- drawing ----

	// saves the next frame as a .ppm file. The name has to stay valid
	void capture(const(char)* file) { captureNext = file; }

	// Waits for the frame before the last one. Has to be called before setChunk() and draw()
	void beginFrame() {
		FrameSlot* s = &slots[frame % framesInFlight];
		if (s.busy) {
			s.fence.wait();
			s.fence.reset();
			s.busy = false;
			measure(frame % framesInFlight);
			if (s.captureFile !is null) saveCapture(*s);
		}
		sweep(*s);
	}

	// how long the graphics card needed for the frame before the last one, and what follows for the size of the picture
	private void measure(uint slot) {
		if (tick == 0) return;
		ulong[2] t;
		if (timers.getResults(slot * 2, 2, t.sizeof, t.ptr, ulong.sizeof, VkQueryResultFlagBits.VK_QUERY_RESULT_64_BIT) != VkResult.VK_SUCCESS) return;
		float ms = min(cast(float)((t[1] - t[0]) * tick * 1e-6), 200.0f);
		gpuMilliseconds += (ms - gpuMilliseconds) * 0.1f;
		if (gpuMilliseconds > gpuTime) scale = max(scale * 0.985f, 0.5f);
		else if (gpuMilliseconds < gpuTime * 0.75f) scale = min(scale * 1.005f, 1.0f);
	}

	// false: there was no image to draw into, the window should perhaps be resized
	bool draw(ref Scene scene) {
		if (needsResize) return false;
		FrameSlot* s = &slots[frame % framesInFlight];
		uint image = swapchain.aquireNextImage(200_000_000, s.imageReady.semaphore, null);
		VkResult result = swapchain.result.result;
		if (result != VkResult.VK_SUCCESS && result != VkResult.VK_SUBOPTIMAL_KHR) {
			swapchain.result.reset();
			if (result != VkResult.VK_TIMEOUT && result != VkResult.VK_NOT_READY) needsResize = true;
			return false;
		}
		if (fixedScale > 0) scale = fixedScale;
		part.width = max(cast(int)(extent.width * scale), 1);
		part.height = max(cast(int)(extent.height * scale), 1);
		upload(*s, scene);
		uploadField(*s, scene);
		s.commands.reset();
		s.commands.begin();
		record(*s, scene, image);
		s.commands.end();
		queue.submit(array(s.commands.commandBuffer), array(s.imageReady.semaphore), array(renderDone[image].semaphore),
			VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, s.fence.fence);
		s.busy = true;
		frame++;
		if (queue.present(array(renderDone[image].semaphore), array(swapchain.swapchain), array(image)) != VkResult.VK_SUCCESS) needsResize = true;
		return true;
	}

	private void upload(ref FrameSlot s, ref Scene scene) {
		// one instance without a transformation for the terrain and the water, then the shapes
		size_t count = 1;
		foreach (ref l; scene.solid) count += l.length;
		foreach (ref l; scene.ghosts) count += l.length;
		count += scene.trunks.length;
		foreach (ref l; scene.leaves) count += l.length;
		ensure(s.instances, count * Instance3D.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
		Instance3D* to = cast(Instance3D*)map(s.instances.buffer, 0, count * Instance3D.sizeof);
		*to++ = Instance3D.init;
		void copy(ref List!Instance3D l) {
			if (l.length > 0) memcpy(to, l.data, l.length * Instance3D.sizeof);
			to += l.length;
		}
		foreach (ref l; scene.solid) copy(l);
		foreach (ref l; scene.ghosts) copy(l);
		copy(scene.trunks);
		foreach (ref l; scene.leaves) copy(l);
		memoryOf(s.instances.buffer).unmap();
		if (scene.water !is null && scene.water.indices.length > 0) {
			s.waterIndexOffset = scene.water.vertices.length * Vertex.sizeof;
			size_t indexSize = scene.water.indices.length * uint.sizeof;
			ensure(s.water, s.waterIndexOffset + indexSize, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VkBufferUsageFlagBits.VK_BUFFER_USAGE_INDEX_BUFFER_BIT);
			write(s.water.buffer, 0, scene.water.vertices.data, s.waterIndexOffset);
			write(s.water.buffer, s.waterIndexOffset, scene.water.indices.data, indexSize);
		}
		if (scene.patches.length > 0) {
			ensure(s.patches, scene.patches.length * WaterPatch.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
			write(s.patches.buffer, 0, scene.patches.data, scene.patches.length * WaterPatch.sizeof);
		}
		if (scene.sprites.length > 0) {
			ensure(s.sprites, scene.sprites.length * Sprite.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
			write(s.sprites.buffer, 0, scene.sprites.data, scene.sprites.length * Sprite.sizeof);
		}
		if (s.moisture.capacity < scene.moisture.length) {
			ensure(s.moisture, scene.moisture.length, VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
			writeBuffer(s, 1, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, s.moisture.buffer.buffer);
		}
		write(s.moisture.buffer, 0, scene.moisture.ptr, scene.moisture.length);
		FrameData f = frameData(scene);
		write(s.frameData.buffer, 0, &f, f.sizeof);
		ensure(s.hud, scene.hud.length * HudVertex.sizeof, VkBufferUsageFlagBits.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
		write(s.hud.buffer, 0, scene.hud.ptr, scene.hud.length * HudVertex.sizeof);
	}

	private Vec3[cascades] shadowCenter;
	private Mat4[cascades] shadowMatrix;
	private bool[cascades] shadowDue;
	private bool shadowsBegun;
	private Vec3 sunRight, sunUp;

	private FrameData frameData(ref Scene scene) {
		FrameData f;
		Camera* eye = &scene.camera;
		float aspect = cast(float)extent.width / extent.height, tanX = eye.tanHalfFov * aspect, tanY = eye.tanHalfFov;
		float[4] four(Vec3 v, float w = 0) { return [v.x, v.y, v.z, w]; }
		f.viewProjection = Mat4.perspective(tanY, aspect, nearPlane, farPlane) * Mat4.view(eye.position, eye.right, eye.up, -eye.forward);
		f.camera = four(eye.position, scene.time);
		f.sun = four(scene.sun, scene.fogDistance);
		f.right = four(eye.right * tanX);
		f.up = four(eye.up * tanY);
		f.forward = four(eye.forward);
		f.screen = [part.width, part.height, nearPlane, farPlane];
		f.water = [scene.underWater ? 1 : 0, scene.seaLevel, cast(float)part.width / extent.width, cast(float)part.height / extent.height];
		// the pixels look at 16 places in turn (Halton sequence)
		f.before = lastView;
		f.past = [lastPart[0], lastPart[1], havePast ? 1 : 0, 0];
		lastView = f.viewProjection;
		lastPart = [f.water[2], f.water[3]];
		havePast = true;
		float halton(uint i, uint base) {
			float r = 0, part = 1;
			for (; i > 0; i /= base) {
				part /= base;
				r += part * (i % base);
			}
			return r;
		}
		float jitterX = (halton(frame % 16 + 1, 2) * 2 - 1) / part.width, jitterY = (halton(frame % 16 + 1, 3) * 2 - 1) / part.height;
		foreach (i; 0 .. 4) {
			f.viewProjection.m[i * 4] += jitterX * f.viewProjection.m[i * 4 + 3];
			f.viewProjection.m[i * 4 + 1] += jitterY * f.viewProjection.m[i * 4 + 3];
		}
		sunRight = normalize(cross(Vec3(0, 1, 0), scene.sun));
		sunUp = cross(scene.sun, sunRight);
		foreach (i; 0 .. cascades) {
			// far away nobody sees that the shadows are a few frames old
			shadowDue[i] = i == 0 || wholeShadows || !shadowsBegun || (i == 1 ? (frame & 1) == 1 : (frame & 3) == 0);
			if (!shadowDue[i]) continue;
			float r = shadowRadius[i], texel = 2 * r / shadowSize;
			Vec3 c = eye.position + eye.forward * (r * 0.75f);
			// only moves by whole pixels, so that the borders of the shadows do not flicker
			float x = floor(dot(c, sunRight) / texel) * texel, y = floor(dot(c, sunUp) / texel) * texel, z = dot(c, scene.sun);
			shadowCenter[i] = sunRight * x + sunUp * y + scene.sun * z;
			// -r .. r to a third of the atlas, the depth grows away from the sun
			Vec3 a = sunRight * (0.5f / r / cascades), b = sunUp * (0.5f / r), d = scene.sun * (-0.5f / shadowDepth);
			shadowMatrix[i] = Mat4.columns(Vec3(a.x, b.x, d.x), Vec3(a.y, b.y, d.y), Vec3(a.z, b.z, d.z),
				Vec3((i + 0.5f) / cascades - x * 0.5f / r / cascades, 0.5f - y * 0.5f / r, 0.5f + z * 0.5f / shadowDepth));
		}
		f.shadow = shadowMatrix;
		return f;
	}

	private void record(ref FrameSlot s, ref Scene scene, uint image) {
		CommandBuffer* c = &s.commands;
		enum graphics = VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_GRAPHICS;
		enum contents = VkSubpassContents.VK_SUBPASS_CONTENTS_INLINE;
		VkRect2D all = VkRect2D(VkOffset2D(0, 0), extent), used = VkRect2D(VkOffset2D(0, 0), part);
		void draws(VkRect2D area) {
			c.setViewport(0, array(VkViewport(0, 0, area.extent.width, area.extent.height, 0, 1)));
			c.setScissor(0, array(area));
		}
		uint timer = frame % framesInFlight * 2;
		c.resetQueryPool(timers.queryPool, timer, 2);
		c.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, timers.queryPool, timer);
		drawnTriangles = 0;
		recordField(s);
		// near parts of the terrain are drawn with finer triangles
		bool divided(GpuMesh* m) { return canDivide && (m.center - scene.camera.position).length - m.radius < dividedDistance; }
		void bindSet() { vkCmdBindDescriptorSets(c.commandBuffer, graphics, sceneLayout.pipelineLayout, 0, 1, &s.set, 0, null); }
		void drawMesh(GpuMesh* m, uint count, uint first) {
			if (m is null || count == 0) return;
			c.bindVertexBuffers(0, array(m.buffer.buffer), array(cast(ulong)0));
			c.bindIndexBuffer(m.buffer.buffer, m.indexOffset, VkIndexType.VK_INDEX_TYPE_UINT32);
			c.drawIndexed(m.indexCount, count, 0, 0, first);
			drawnTriangles += m.indexCount / 3 * count;
		}
		void drawDivided(GpuMesh* m) {
			if (!onProcessor) return drawMesh(m, 1, 0);
			// llvmpipe loses triangles when a single call makes too many of them
			c.bindVertexBuffers(0, array(m.buffer.buffer), array(cast(ulong)0));
			c.bindIndexBuffer(m.buffer.buffer, m.indexOffset, VkIndexType.VK_INDEX_TYPE_UINT32);
			for (uint i = 0; i < m.indexCount; i += 24) c.drawIndexed(min(24u, m.indexCount - i), 1, i, 0, 0);
			drawnTriangles += m.indexCount / 3;
		}
		uint solids = 0;
		foreach (ref l; scene.solid) solids += l.length;
		uint firstTrunk = 1 + solids;
		foreach (ref l; scene.ghosts) firstTrunk += l.length;
		void drawLeaves(uint share) {
			uint from = firstTrunk + scene.trunks.length;
			c.bindVertexBuffers(0, array(s.instances.buffer.buffer), array(cast(ulong)0));
			foreach (i, ref l; scene.leaves) {
				if (l.length > 0) c.draw(leafCards[i] / share * 6, l.length, 0, from);
				drawnTriangles += leafCards[i] / share * 2 * l.length;
				from += l.length;
			}
		}

		// ---- shadows ----
		if (!shadowsBegun) {
			enum VkAccessFlags both = VkAccessFlagBits.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VkAccessFlagBits.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
			c.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, [], [], array(
				imageMemoryBarrier(0, both, VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, shadowMap.image.image, wholeImage(VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT))));
			shadowsBegun = true;
		}
		c.beginRenderPass(shadowPass, shadowBuffer, VkRect2D(VkOffset2D(0, 0), VkExtent2D(shadowSize * cascades, shadowSize)), [], contents);
		bindSet();
		c.bindPipeline(pipelines[Pipeline.shadow], graphics);
		c.bindVertexBuffers(1, array(s.instances.buffer.buffer), array(cast(ulong)0));
		foreach (i; 0 .. cascades) {
			if (!shadowDue[i]) continue;
			VkClearAttachment[1] farAway;
			farAway[0].aspectMask = VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT;
			farAway[0].clearValue.depthStencil = VkClearDepthStencilValue(1, 0);
			VkClearRect[1] where = [VkClearRect(VkRect2D(VkOffset2D(i * shadowSize, 0), VkExtent2D(shadowSize, shadowSize)), 0, 1)];
			c.clearAttachments(farAway[], where[]);
			c.setViewport(0, array(VkViewport(i * shadowSize, 0, shadowSize, shadowSize, 0, 1)));
			c.setScissor(0, array(VkRect2D(VkOffset2D(i * shadowSize, 0), VkExtent2D(shadowSize, shadowSize))));
			c.pushConstants(sceneLayout, cascadeStages, 0, int.sizeof, &i);
			foreach (k; 0 .. i == 0 && canDivide ? 2 : 1) {
				if (k == 1) c.bindPipeline(pipelines[Pipeline.dividedShadow], graphics);
				foreach (m; chunks[]) {
					if (m is null || (i == 0 && divided(m)) != (k == 1)) continue;
					Vec3 o = m.center - shadowCenter[i];
					float reach = m.radius + shadowRadius[i];
					if (dot(o, sunRight) < reach && dot(o, sunRight) > -reach && dot(o, sunUp) < reach && dot(o, sunUp) > -reach) {
						if (k == 1) drawDivided(m);
						else drawMesh(m, 1, 0);
					}
				}
				if (k == 1) c.bindPipeline(pipelines[Pipeline.shadow], graphics);
			}
			uint first = 1;
			foreach (k, ref l; scene.solid) {
				drawMesh(shapeMeshes[k], l.length, first);
				first += l.length;
			}
			drawMesh(trunk, scene.trunks.length, firstTrunk);
			c.bindPipeline(pipelines[Pipeline.leafShadow], graphics);
			drawLeaves(3);
			c.bindPipeline(pipelines[Pipeline.shadow], graphics);
		}
		c.endRenderPass();

		// ---- opaque ----
		Camera* eye = &scene.camera;
		VkClearValue[2] clear;
		clear[1].depthStencil = VkClearDepthStencilValue(0, 0);
		c.beginRenderPass(opaquePass, opaqueBuffer, used, clear[], contents);
		bindSet();
		draws(used);
		c.bindPipeline(pipelines[Pipeline.sky], graphics);
		c.draw(3, 1, 0, 0);
		c.bindPipeline(pipelines[Pipeline.solid], graphics);
		c.bindVertexBuffers(1, array(s.instances.buffer.buffer), array(cast(ulong)0));
		uint first = 1;
		foreach (i, ref l; scene.solid) {
			drawMesh(shapeMeshes[i], l.length, first);
			first += l.length;
		}
		drawMesh(trunk, scene.trunks.length, firstTrunk);
		c.bindPipeline(pipelines[Pipeline.leaves], graphics);
		drawLeaves(1);
		View view = View(*eye, cast(float)extent.width / extent.height);
		bool visible(GpuMesh* m) { return m !is null && view.sees(m.center, m.radius); }
		c.bindPipeline(pipelines[Pipeline.terrain], graphics);
		c.bindVertexBuffers(1, array(s.instances.buffer.buffer), array(cast(ulong)0));
		foreach (m; chunks[]) if (visible(m) && !divided(m)) drawMesh(m, 1, 0);
		if (canDivide) {
			int picture = -1;
			c.pushConstants(sceneLayout, cascadeStages, 0, int.sizeof, &picture);
			c.bindPipeline(pipelines[Pipeline.dividedTerrain], graphics);
			foreach (m; chunks[]) if (visible(m) && divided(m)) drawDivided(m);
		}
		c.bindPipeline(pipelines[Pipeline.grass], graphics);
		foreach (m; chunks[]) {
			if (!visible(m) || m.tuftCount == 0) continue;
			float near = (m.center - eye.position).length - m.radius;
			if (near > grassDistance) continue;
			int detail = near < 12 ? 1 : 0;
			c.pushConstants(sceneLayout, cascadeStages, 0, int.sizeof, &detail);
			uint count = cast(uint)(m.tuftCount * clamp(1.15f - near / grassDistance, 0.25f, 1));
			c.bindVertexBuffers(0, array(m.buffer.buffer), array(cast(ulong)m.tuftOffset));
			c.draw(detail ? 90 : 27, count, 0, 0);
			drawnTriangles += count * (detail ? 30 : 9);
		}
		c.endRenderPass();

		// ---- copies that the water can read while it is drawn ----
		enum colorAspect = VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT, depthAspect = VkImageAspectFlagBits.VK_IMAGE_ASPECT_DEPTH_BIT;
		enum source = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, destination = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
		enum undefined = VkImageLayout.VK_IMAGE_LAYOUT_UNDEFINED, read = VkImageLayout.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		enum transfer = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT, fragment = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
		enum written = VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, readable = VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT;
		c.pipelineBarrier(fragment | transfer, transfer, 0, [], [], array(
			imageMemoryBarrier(0, written, undefined, destination, colorCopy.image.image, wholeImage(colorAspect)),
			imageMemoryBarrier(0, written, undefined, destination, depthCopy.image.image, wholeImage(depthAspect))));
		void copy(ref Target from, ref Target to, VkImageAspectFlags aspect) {
			auto layers = VkImageSubresourceLayers(aspect, 0, 0, 1);
			c.copyImage(from.image.image, to.image.image, source, destination, layers, VkOffset3D(0, 0, 0), layers, VkOffset3D(0, 0, 0), VkExtent3D(part.width, part.height, 1));
		}
		copy(color, colorCopy, colorAspect);
		copy(depth, depthCopy, depthAspect);
		c.pipelineBarrier(transfer, fragment, 0, [], [], array(
			imageMemoryBarrier(written, readable, destination, read, colorCopy.image.image, wholeImage(colorAspect)),
			imageMemoryBarrier(written, readable, destination, read, depthCopy.image.image, wholeImage(depthAspect))));

		// ---- occlusion ----
		VkRect2D half = VkRect2D(VkOffset2D(0, 0), VkExtent2D((part.width + 1) / 2, (part.height + 1) / 2));
		c.beginRenderPass(occlusionPass, occlusionBuffer, half, [], contents);
		bindSet();
		draws(half);
		c.bindPipeline(pipelines[Pipeline.occlusion], graphics);
		c.draw(3, 1, 0, 0);
		c.endRenderPass();

		// ---- water and what is transparent ----
		c.beginRenderPass(waterPass, waterBuffer, used, [], contents);
		bindSet();
		draws(used);
		c.bindPipeline(pipelines[Pipeline.shade], graphics);
		c.draw(3, 1, 0, 0);
		c.bindPipeline(pipelines[Pipeline.water], graphics);
		c.bindVertexBuffers(1, array(s.instances.buffer.buffer), array(cast(ulong)0));
		if (scene.water !is null && scene.water.indices.length > 0) {
			c.bindVertexBuffers(0, array(s.water.buffer.buffer), array(cast(ulong)0));
			c.bindIndexBuffer(s.water.buffer.buffer, s.waterIndexOffset, VkIndexType.VK_INDEX_TYPE_UINT32);
			c.drawIndexed(scene.water.indices.length, 1, 0, 0, 0);
			drawnTriangles += scene.water.indices.length / 3;
		}
		if (scene.patches.length > 0) {
			c.bindPipeline(pipelines[Pipeline.surface], graphics);
			c.bindVertexBuffers(0, array(s.patches.buffer.buffer), array(cast(ulong)0));
			c.bindIndexBuffer(patch.buffer.buffer, patch.indexOffset, VkIndexType.VK_INDEX_TYPE_UINT32);
			c.drawIndexed(patch.indexCount, scene.patches.length, 0, 0, 0);
			drawnTriangles += patch.indexCount / 3 * scene.patches.length;
		}
		if (scene.sprites.length > 0) {
			c.bindPipeline(pipelines[Pipeline.sprite], graphics);
			c.bindVertexBuffers(0, array(s.sprites.buffer.buffer), array(cast(ulong)0));
			c.draw(6, scene.sprites.length, 0, 0);
		}
		c.bindPipeline(pipelines[Pipeline.rays], graphics);
		c.draw(3, 1, 0, 0);
		c.bindVertexBuffers(1, array(s.instances.buffer.buffer), array(cast(ulong)0));
		c.bindPipeline(pipelines[Pipeline.ghost], graphics);
		first = 1 + solids;
		foreach (i, ref l; scene.ghosts) {
			drawMesh(shapeMeshes[i], l.length, first);
			first += l.length;
		}
		c.endRenderPass();

		// ---- together with the pictures before ----
		uint slot = frame % framesInFlight;
		if (!joinedBegun) {
			c.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, fragment, 0, [], [], array(
				imageMemoryBarrier(0, readable, undefined, read, joined[1 - slot].image.image, wholeImage(colorAspect))));
			joinedBegun = true;
		}
		c.beginRenderPass(temporalPass, joinedBuffers[slot], used, [], contents);
		bindSet();
		draws(used);
		c.bindPipeline(pipelines[Pipeline.temporal], graphics);
		c.draw(3, 1, 0, 0);
		c.endRenderPass();

		// ---- glow ----
		VkImageSubresourceRange level(uint i, uint count = 1) { return VkImageSubresourceRange(colorAspect, i, count, 0, 1); }
		c.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, transfer, 0, [], [], array(
			imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, read, source, joined[slot].image.image, wholeImage(colorAspect)),
			imageMemoryBarrier(0, written, undefined, destination, glow.image.image, level(0, glowLevels))));
		int fromX = part.width, fromY = part.height;
		foreach (uint i; 0 .. glowLevels) {
			int toX = max(fromX / 2, 1), toY = max(fromY / 2, 1);
			VkOffset3D[2] all_ = [VkOffset3D(0, 0, 0), VkOffset3D(fromX, fromY, 1)], smaller = [VkOffset3D(0, 0, 0), VkOffset3D(toX, toY, 1)];
			c.blitImage(i == 0 ? joined[slot].image : glow.image, glow.image, source, destination, VkImageSubresourceLayers(colorAspect, i == 0 ? 0 : i - 1, 0, 1), all_,
				VkImageSubresourceLayers(colorAspect, i, 0, 1), smaller, VkFilter.VK_FILTER_LINEAR);
			c.pipelineBarrier(transfer, transfer, 0, [], [], array(imageMemoryBarrier(written, VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, destination, source, glow.image.image, level(i))));
			fromX = toX;
			fromY = toY;
		}
		c.pipelineBarrier(transfer, fragment, 0, [], [], array(
			imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, readable, source, read, joined[slot].image.image, wholeImage(colorAspect)),
			imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, readable, source, read, glow.image.image, level(0, glowLevels))));

		// ---- final ----
		c.beginRenderPass(finalPass, framebuffers[image], all, [], contents);
		bindSet();
		c.bindPipeline(pipelines[Pipeline.final_], graphics);
		c.draw(3, 1, 0, 0);
		if (scene.hud.length > 0) {
			float[2] size = [extent.width, extent.height];
			c.bindPipeline(pipelines[Pipeline.hud], graphics);
			c.bindDescriptorSets(graphics, hudLayout, 0, array(hudSet), []);
			c.pushConstants(hudLayout, VkShaderStageFlagBits.VK_SHADER_STAGE_VERTEX_BIT, 0, size.sizeof, size.ptr);
			c.bindVertexBuffers(0, array(s.hud.buffer.buffer), array(cast(ulong)0));
			c.draw(cast(uint)scene.hud.length, 1, 0, 0);
		}
		c.endRenderPass();
		c.writeTimestamp(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, timers.queryPool, timer + 1);
		if (captureNext !is null) recordCapture(s, image);
	}

	private void recordCapture(ref FrameSlot s, uint image) {
		s.captureFile = captureNext;
		captureNext = null;
		ensure(s.capture, cast(size_t)extent.width * extent.height * 4, VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_DST_BIT);
		enum color = VkImageAspectFlagBits.VK_IMAGE_ASPECT_COLOR_BIT;
		enum present = VkImageLayout.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR, source = VkImageLayout.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
		enum transfer = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT;
		s.commands.pipelineBarrier(VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, transfer, 0, [], [],
			array(imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, present, source, swapchain.images[image], wholeImage(color))));
		VkBufferImageCopy region;
		region.imageSubresource = VkImageSubresourceLayers(color, 0, 0, 1);
		region.imageExtent = VkExtent3D(extent.width, extent.height, 1);
		vkCmdCopyImageToBuffer(s.commands.commandBuffer, swapchain.images[image], source, s.capture.buffer.buffer, 1, &region);
		s.commands.pipelineBarrier(transfer, VkPipelineStageFlagBits.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_HOST_BIT, 0,
			array(memoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, VkAccessFlagBits.VK_ACCESS_HOST_READ_BIT)), [],
			array(imageMemoryBarrier(VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT, 0, source, present, swapchain.images[image], wholeImage(color))));
	}

	private void saveCapture(ref FrameSlot s) {
		size_t pixels = cast(size_t)extent.width * extent.height;
		const(ubyte)* p = cast(const(ubyte)*)map(s.capture.buffer, 0, pixels * 4);
		FILE* f = fopen(s.captureFile, "wb");
		if (f !is null) {
			ubyte* rgb = cast(ubyte*)malloc(pixels * 3);
			int red = colorFormat == VkFormat.VK_FORMAT_B8G8R8A8_UNORM ? 2 : 0;
			foreach (i; 0 .. pixels) {
				rgb[i * 3] = p[i * 4 + red];
				rgb[i * 3 + 1] = p[i * 4 + 1];
				rgb[i * 3 + 2] = p[i * 4 + 2 - red];
			}
			fprintf(f, "P6\n%u %u\n255\n", extent.width, extent.height);
			fwrite(rgb, 1, pixels * 3, f);
			fclose(f);
			free(rgb);
		}
		memoryOf(s.capture.buffer).unmap();
		s.captureFile = null;
	}
}
