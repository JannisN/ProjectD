module mc.gpu_data;

// What the renderer and its shaders have in common

import vulkan;
import vulkan_core;
import mc.mesh : Vertex;
import mc.vmath : Mat4;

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

// uniform buffer of the path tracer and the anti aliasing (std140, see shaders/frame.glsl)
struct FrameParams {
	float[4] pos;
	float[4] forward; // w: tan(fov/2)
	float[4] right; // w: aspect ratio
	float[4] up;
	float[4] prevPos;
	float[4] prevForward;
	float[4] prevRight;
	float[4] prevUp;
	float[4] sun; // w: time
	uint[4] misc; // frame number, bounces of the reference, width, height
	uint[4] settings; // discard history, maximum history length, blocks that a texture covers, features
	uint[4] target; // size of the output image, discard the anti aliasing history, path traced
	float[4] jitter; // now, in the last frame
	float[4] limits; // length of the longest ray, unused, factor for the samples in the radiance cache
	int[4] grid; // first cell of the light grid
	uint[8] changes; // see GpuChange
	Mat4 viewProj; // with jitter
	Mat4 viewProjNow; // without
	Mat4 viewProjBefore;
}
static assert(FrameParams.sizeof == 17 * 16 + 3 * 64);

enum GpuChange : uint {
	valid = 1, everything = 2,
	wide = 4, // reaches further than the next chunk
}

struct PassPush {
	uint[4] pass; // depends on the pass
}

// per thing that is drawn (shaders/instance.glsl)
struct InstanceData {
	float[4][3] now = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]; // rows of a matrix
	float[4][3] before = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]];
	uint light = 0xffffffff; // sky and block light, all bits: that of the vertices
	uint flags; // 1: moves, 2: was hit
}
static assert(InstanceData.sizeof == 104);

// Vertex buffers: 0 the mesh, 1 the instances, 2 the mesh as it was in the last frame (g-buffer only)
__gshared VkVertexInputBindingDescription[3] vertexBindings = [
	VkVertexInputBindingDescription(0, Vertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX),
	VkVertexInputBindingDescription(1, InstanceData.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_INSTANCE),
	VkVertexInputBindingDescription(2, Vertex.sizeof, VkVertexInputRate.VK_VERTEX_INPUT_RATE_VERTEX),
];
__gshared VkVertexInputAttributeDescription[14] vertexAttributes = [
	VkVertexInputAttributeDescription(0, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 0),
	VkVertexInputAttributeDescription(1, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 12),
	VkVertexInputAttributeDescription(2, 0, VkFormat.VK_FORMAT_R32_SFLOAT, 24),
	VkVertexInputAttributeDescription(3, 0, VkFormat.VK_FORMAT_R16G16_UNORM, 28), // sky and block light
	VkVertexInputAttributeDescription(4, 0, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 32), // texture coordinates
	VkVertexInputAttributeDescription(5, 0, VkFormat.VK_FORMAT_R32_UINT, 44), // material
	VkVertexInputAttributeDescription(6, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 0),
	VkVertexInputAttributeDescription(7, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 16),
	VkVertexInputAttributeDescription(8, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 32),
	VkVertexInputAttributeDescription(9, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 48),
	VkVertexInputAttributeDescription(10, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 64),
	VkVertexInputAttributeDescription(11, 1, VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT, 80),
	VkVertexInputAttributeDescription(12, 1, VkFormat.VK_FORMAT_R32G32_UINT, 96),
	VkVertexInputAttributeDescription(13, 2, VkFormat.VK_FORMAT_R32G32B32_SFLOAT, 0), // position in the last frame
];

// The images. Of those with two versions one belongs to this frame and one to the last
enum Target {
	// path tracer (render resolution), see shaders/common.glsl
	normal0, normal1, distance0, distance1, albedo, bumped, water, added,
	noisyDirect0, noisyDirect1, noisyIndirect0, noisyIndirect1,
	historyDirect0, historyDirect1, historyIndirect0, historyIndirect1, moments0, moments1,
	filteredDirect0, filteredDirect1, filteredIndirect0, filteredIndirect1, // (these take turns within the frame)
	gradient0, gradient1, // a third of the size
	reference, // only while it is needed
	// result of the scene pass (render resolution) and the anti aliasing history (window resolution)
	motion, sceneColor, sceneDepth, taa0, taa1,
	count
}
enum int firstSharedTarget = Target.motion;

VkFormat targetFormat(int i) {
	switch (i) {
		case Target.normal0, Target.normal1, Target.bumped: return VkFormat.VK_FORMAT_R16G16_SFLOAT;
		case Target.distance0, Target.distance1, Target.water, Target.sceneDepth: return VkFormat.VK_FORMAT_R32_SFLOAT;
		case Target.albedo: return VkFormat.VK_FORMAT_R8G8B8A8_UNORM;
		case Target.added, Target.noisyDirect0, Target.noisyDirect1, Target.noisyIndirect0, Target.noisyIndirect1: return VkFormat.VK_FORMAT_R32_UINT;
		case Target.reference: return VkFormat.VK_FORMAT_R32G32B32A32_SFLOAT;
		default: return VkFormat.VK_FORMAT_R16G16B16A16_SFLOAT;
	}
}

// is it an output of a render pass
bool isAttachment(int i) {
	switch (i) {
		case Target.normal0, Target.normal1, Target.distance0, Target.distance1, Target.albedo, Target.bumped, Target.motion, Target.water,
			Target.sceneColor, Target.sceneDepth: return true;
		default: return false;
	}
}

// the compute shaders of the path tracer in the order in which they run
enum TracePass { cacheUpdate, cacheResolve, direct, indirect, gradient, gradientFilter, temporal, atrous, composite, reference, debugView, count }
static immutable string[TracePass.count] traceShaderNames = ["cache_update", "cache_resolve", "direct", "indirect", "gradient",
	"gradient_filter", "temporal", "atrous", "composite", "reference", "debug"];

enum uint cacheEntries = 1 << 18, cacheEntrySize = 32; // see shaders/cache.glsl
enum uint directIterations = 5, indirectIterations = 5; // of the a-trous filter

// collects what a descriptor set refers to
struct SetWriter {
	private enum int capacity = 48;
	private VkWriteDescriptorSet[capacity] writes;
	private VkDescriptorImageInfo[capacity] images;
	private VkDescriptorBufferInfo[capacity] buffers;
	private int count;

	private VkWriteDescriptorSet* next(uint binding, uint element, VkDescriptorType type) {
		assert(count < capacity);
		VkWriteDescriptorSet* w = &writes[count++];
		*w = VkWriteDescriptorSet();
		w.sType = VkStructureType.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w.dstBinding = binding;
		w.dstArrayElement = element;
		w.descriptorCount = 1;
		w.descriptorType = type;
		return w;
	}
	void image(uint binding, uint element, VkImageView view) {
		images[count] = VkDescriptorImageInfo(null, view, VkImageLayout.VK_IMAGE_LAYOUT_GENERAL);
		next(binding, element, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE);
	}
	void sampled(uint binding, VkSampler sampler, VkImageView view, VkImageLayout layout) {
		images[count] = VkDescriptorImageInfo(sampler, view, layout);
		next(binding, 0, VkDescriptorType.VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER);
	}
	void storage(uint binding, VkBuffer buffer) {
		buffers[count] = VkDescriptorBufferInfo(buffer, 0, VK_WHOLE_SIZE);
		next(binding, 0, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER);
	}
	void uniform(uint binding, VkBuffer buffer) {
		buffers[count] = VkDescriptorBufferInfo(buffer, 0, VK_WHOLE_SIZE);
		next(binding, 0, VkDescriptorType.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER);
	}
	// info has to exist until finish
	void accelerationStructure(uint binding, VkWriteDescriptorSetAccelerationStructureKHR* info) {
		next(binding, 0, VkDescriptorType.VK_DESCRIPTOR_TYPE_ACCELERATION_STRUCTURE_KHR).pNext = info;
	}
	void finish(VkDevice device, VkDescriptorSet set) {
		foreach (i; 0 .. count) {
			writes[i].dstSet = set;
			writes[i].pImageInfo = &images[i];
			writes[i].pBufferInfo = &buffers[i];
		}
		vkUpdateDescriptorSets(device, count, writes.ptr, 0, null);
		count = 0;
	}
}
