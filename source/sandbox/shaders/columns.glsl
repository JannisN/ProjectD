// the state of the columns of the world, see Moisture in water.d

struct Column {
	float level; // of the water (-100: dry)
	float wet; // the ground is wet up to here
	float bottom;
	uint state; // foam in the second byte, velocity in the upper two
	float surface; // level, continued behind the shore
};
layout(set = 0, binding = 1, std430) readonly buffer Columns { Column column[]; };
