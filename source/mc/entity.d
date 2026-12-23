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
	zombie, // hunts players in the survival mode
	minecart, // see rails.d
	item, // lies on the ground, look: item | count << 8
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
	EntityType("zombie", 0.3f, 1.8f, 1.0f, 20),
	EntityType("minecart", 0.45f, 0.75f, 0, 1),
	EntityType("item", 0.12f, 0.25f, 0, 1),
];

// it lives, the others are things
bool isCreature(ubyte kind) {
	return kind <= EntityKind.zombie;
}
