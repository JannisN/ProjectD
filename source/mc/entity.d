module mc.entity;

// Entities are things that move around on their own. The server simulates them (entities.d), the clients
// only draw them (mesh.d).
//
// To add a kind: add it to EntityKind and entityTypes, give it a behaviour in entities.d and a model in
// meshEntity (mesh.d).

enum EntityKind : ubyte {
	human,
	count
}

struct EntityType {
	string name; // for /summon
	float radius, height; // the box that collides with the world
	float speed; // blocks per second
}

static immutable EntityType[EntityKind.count] entityTypes = [
	EntityType("human", 0.3f, 1.8f, 1.6f),
];
