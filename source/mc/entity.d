module mc.entity;

// Entities are things that move around on their own. The server simulates them (entities.d), the clients
// only draw them (mesh.d).
//
// To add a kind: add it to EntityKind and entityTypes, give it a behaviour in entities.d and a model in
// meshEntity (mesh.d).

enum EntityKind : ubyte {
	human,
	sheep,
	pig,
	chicken,
	cow,
	zombie, // the ones from here on hunt players in the survival mode
	skeleton, // shoots arrows
	spider, // fast, jumps at its prey
	creeper, // blows itself up
	minecart, // see rails.d
	item, // lies on the ground, look: item | count << 8
	arrow, // flies until it hits something
	count
}

struct EntityType {
	string name; // for /summon
	float radius, height; // the box that collides with the world
	float speed; // blocks per second
	int health;
}

static immutable EntityType[EntityKind.count] entityTypes = [
	EntityType("human", 0.3f, 1.8f, 1.6f, 20),
	EntityType("sheep", 0.35f, 1.15f, 1.1f, 8),
	EntityType("pig", 0.35f, 0.95f, 1.1f, 10),
	EntityType("chicken", 0.2f, 0.75f, 1.0f, 4),
	EntityType("cow", 0.42f, 1.35f, 1.0f, 12),
	EntityType("zombie", 0.3f, 1.8f, 1.0f, 20),
	EntityType("skeleton", 0.3f, 1.8f, 1.1f, 16),
	EntityType("spider", 0.5f, 0.8f, 1.5f, 14),
	EntityType("creeper", 0.3f, 1.6f, 1.05f, 18),
	EntityType("minecart", 0.45f, 0.75f, 0, 1),
	EntityType("item", 0.12f, 0.25f, 0, 1),
	EntityType("arrow", 0.1f, 0.2f, 0, 1),
];

// it lives, the others are things
bool isCreature(ubyte kind) {
	return kind <= EntityKind.creeper;
}
bool isMonster(ubyte kind) {
	return kind >= EntityKind.zombie && kind <= EntityKind.creeper;
}
