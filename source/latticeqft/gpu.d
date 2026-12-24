module latticeqft.gpu;

// Vulkan compute: one device, one queue, one command buffer. All shaders share one pipeline layout with
// four storage buffers and the push constants, so a step of the simulation is just record(shader, push, groups).

import vulkan;
import vulkan : Result;
import vulkan_core;
import vulkan_tools;
import utils;
import functions;

enum Kernel {
	init, heatbath, overrelax, flowForce, flowStep, plaquette, measure, polyakov, wilson, count
}
private static immutable string[Kernel.count] kernelCode = [
	import("init.spv"), import("heatbath.spv"), import("overrelax.spv"), import("flow_force.spv"), import("flow_step.spv"),
	import("plaquette.spv"), import("measure.spv"), import("polyakov.spv"), import("wilson.spv")
];

// which links the shaders work on
enum Field {
	gauge, // the configuration of the markov chain
	flow, // the copy that is smoothed by the gradient flow
	count
}

private bool worked(ref Result r) {
	return r.result == VkResult.VK_SUCCESS;
}

// keep in sync with the push constants in shaders/su3.glsl
struct Push {
	uint[4] size;
	uint parity;
	uint mu;
	uint sweep;
	uint seed;
	uint offset;
	float beta = 0;
	float a = 0, b = 0;
	uint flags;
}

struct Gpu {
	Instance instance;
	Device device;
	Queue* queue;
	CommandPool commandPool;
	CommandBuffer commands;
	Fence fence;
	MemoryAllocator allocator;
	DescriptorSetLayout setLayout;
	DescriptorPool pool;
	DescriptorSet[Field.count] sets;
	PipelineLayout layout;
	Shader[Kernel.count] shaders;
	ComputePipeline[Kernel.count] pipelines;
	AllocatedResource!Buffer[Field.count] links;
	AllocatedResource!Buffer force;
	// read by the cpu, permanently mapped
	Buffer sumBuffer, densityBuffer;
	Memory sumMemory, densityMemory;
	float* sums;
	float* density;
	char[256] name = 0;
	bool software; // the device is a cpu
	bool failed;

	@disable this(ref return scope Gpu rhs);

	// deviceIndex < 0: the first one that is not a cpu, or else the first one
	bool initialize(uint maxSites, int deviceIndex, bool validation) {
		const(char)*[1] layerStorage;
		layerStorage[0] = "VK_LAYER_KHRONOS_validation";
		const(char)*[] layers = layerStorage[0 .. validation ? 1 : 0];
		instance = Instance("latticeqft", 1, VK_API_VERSION_1_1, layers, null);
		if (instance.instance == null || instance.physicalDevices.length == 0) {
			writeln("no vulkan device found");
			return false;
		}
		if (deviceIndex < 0) {
			deviceIndex = 0;
			foreach_reverse (i; 0 .. instance.physicalDevices.length) {
				if (instance.physicalDevices[i].properties.deviceType != VkPhysicalDeviceType.VK_PHYSICAL_DEVICE_TYPE_CPU) deviceIndex = cast(int) i;
			}
		}
		if (deviceIndex >= instance.physicalDevices.length) {
			writeln("there is no vulkan device ", deviceIndex);
			return false;
		}
		PhysicalDevice* physical = &instance.physicalDevices[deviceIndex];
		software = physical.properties.deviceType == VkPhysicalDeviceType.VK_PHYSICAL_DEVICE_TYPE_CPU;
		foreach (i, c; physical.properties.deviceName) name[i] = c;

		uint family = uint.max;
		foreach_reverse (i; 0 .. physical.queueFamilyProperties.length) {
			if (physical.queueFamilyProperties[i].queueFlags & VkQueueFlagBits.VK_QUEUE_COMPUTE_BIT) family = cast(uint) i;
		}
		if (family == uint.max) {
			writeln("the device has no compute queue");
			return false;
		}
		QueueCreateInfo[1] queues;
		queues[0] = createQueue(family, 1);
		VkPhysicalDeviceFeatures features; // nothing optional is needed
		device = Device(*physical, features, null, null, queues[]);
		if (!worked(device.result)) {
			writeln("the device could not be created: ", cast(int) device.result.result);
			return false;
		}
		queue = &device.queues[0];
		commandPool = device.createCommandPool(family, VkCommandPoolCreateFlagBits.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT);
		commands = commandPool.allocateCommandBuffer(VkCommandBufferLevel.VK_COMMAND_BUFFER_LEVEL_PRIMARY);
		fence = device.createFence();
		allocator.device = &device;

		enum uint storage = VkBufferUsageFlagBits.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
		enum uint source = VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
		enum uint target = VkBufferUsageFlagBits.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
		enum uint local = VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
		foreach (ref l; links) {
			l = AllocatedResource!Buffer(device.createBuffer(0, cast(ulong) maxSites * 4 * 48, storage | source | target));
			allocator.allocate(l, local);
		}
		force = AllocatedResource!Buffer(device.createBuffer(0, cast(ulong) maxSites * 4 * 32, storage));
		allocator.allocate(force, local);
		// the largest user are the wilson loops: 48 sums per workgroup of 64 sites
		sumBuffer = device.createBuffer(0, cast(ulong) maxSites / 64 * 48 * float.sizeof, storage);
		sums = cast(float*) allocateMapped(sumBuffer, sumMemory);
		densityBuffer = device.createBuffer(0, cast(ulong) maxSites * 2 * float.sizeof, storage);
		density = cast(float*) allocateMapped(densityBuffer, densityMemory);
		if (sums == null || density == null || !worked(links[0].result) || !worked(links[1].result) || !worked(force.result)) {
			writeln("not enough memory on the device");
			return false;
		}

		enum uint compute = VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT;
		VkDescriptorSetLayoutBinding[4] bindings;
		foreach (i, ref b; bindings) b = VkDescriptorSetLayoutBinding(cast(uint) i, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, compute, null);
		setLayout = device.createDescriptorSetLayout(bindings[]);
		VkDescriptorPoolSize[1] poolSize;
		poolSize[0] = VkDescriptorPoolSize(VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 4 * Field.count);
		pool = device.createDescriptorPool(0, Field.count, poolSize[]);
		foreach (i, ref set; sets) {
			set = pool.allocateSet(setLayout);
			VkBuffer[4] buffers;
			buffers[0] = links[i].t.buffer;
			buffers[1] = force.t.buffer;
			buffers[2] = sumBuffer.buffer;
			buffers[3] = densityBuffer.buffer;
			foreach (binding, buffer; buffers) {
				auto write = WriteDescriptorSet(cast(uint) binding, VkDescriptorType.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, buffer);
				write.writeDescriptorSet.pBufferInfo = &write.bufferInfo;
				set.write(write.writeDescriptorSet);
			}
		}
		VkDescriptorSetLayout[1] setLayouts;
		setLayouts[0] = setLayout.descriptorSetLayout;
		VkPushConstantRange[1] ranges;
		ranges[0] = VkPushConstantRange(compute, 0, Push.sizeof);
		layout = device.createPipelineLayout(setLayouts[], ranges[]);
		foreach (int i; 0 .. cast(int) Kernel.count) {
			shaders[i] = device.createShader(kernelCode[i]);
			pipelines[i] = device.createComputePipeline(shaders[i], "main", layout, null, 0, null, null);
			if (!worked(pipelines[i].result)) {
				writeln("pipeline ", cast(int) i, " could not be created");
				return false;
			}
		}
		return true;
	}

	private void* allocateMapped(ref Buffer buffer, ref Memory memory) {
		enum uint visible = VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
		// reading memory that is not cached is very slow, but not every device has it
		uint type = buffer.chooseHeap(visible | VkMemoryPropertyFlagBits.VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
		if (type == uint.max) type = buffer.chooseHeap(visible);
		memory = device.allocateMemory(buffer.getMemoryRequirements().size, type);
		if (!worked(memory.result)) return null;
		buffer.bind(memory, 0);
		return memory.map(0, VK_WHOLE_SIZE);
	}

	void begin() {
		commands.begin(VkCommandBufferUsageFlagBits.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT);
	}
	void record(Kernel kernel, Field field, Push push, uint invocations) {
		commands.bindPipeline(pipelines[kernel], VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE);
		VkDescriptorSet[1] set;
		set[0] = sets[field].descriptorSet;
		commands.bindDescriptorSets(VkPipelineBindPoint.VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, set[], null);
		commands.pushConstants(layout, VkShaderStageFlagBits.VK_SHADER_STAGE_COMPUTE_BIT, 0, Push.sizeof, &push);
		commands.dispatch((invocations + 63) / 64, 1, 1);
		barrier();
	}
	// flow links = gauge links
	void copyGaugeToFlow(uint siteCount) {
		commands.copyBuffer(links[Field.gauge].t, 0, links[Field.flow].t, 0, cast(ulong) siteCount * 4 * 48);
		barrier();
	}
	// everything before is finished and visible for everything after it
	private void barrier() {
		enum uint shader = VkAccessFlagBits.VK_ACCESS_SHADER_READ_BIT | VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT;
		enum uint transfer = VkAccessFlagBits.VK_ACCESS_TRANSFER_READ_BIT | VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT;
		enum uint stages = VkPipelineStageFlagBits.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_TRANSFER_BIT;
		VkMemoryBarrier[1] b;
		b[0] = memoryBarrier(VkAccessFlagBits.VK_ACCESS_SHADER_WRITE_BIT | VkAccessFlagBits.VK_ACCESS_TRANSFER_WRITE_BIT, shader | transfer | VkAccessFlagBits.VK_ACCESS_HOST_READ_BIT);
		commands.pipelineBarrier(stages, stages | VkPipelineStageFlagBits.VK_PIPELINE_STAGE_HOST_BIT, 0, b[], null, null);
	}
	// runs what was recorded since begin and waits for it
	void submit() {
		commands.end();
		VkCommandBuffer[1] buffers;
		buffers[0] = commands.commandBuffer;
		VkSubmitInfo[1] info;
		info[0].sType = VkStructureType.VK_STRUCTURE_TYPE_SUBMIT_INFO;
		info[0].commandBufferCount = 1;
		info[0].pCommandBuffers = buffers.ptr;
		if (queue.submit(info[], fence.fence) != VkResult.VK_SUCCESS || fence.wait() != VkResult.VK_SUCCESS) {
			if (!failed) writeln("the gpu has failed (device lost?), the results are not usable");
			failed = true;
			return;
		}
		fence.reset();
		commands.reset();
	}
}
