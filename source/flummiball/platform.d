module flummiball.platform;

// Functions of index.html apart from the ones for webgl.

extern(C) void startLoop();
extern(C) double preciseTime(); // seconds
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);

// same order as in index.html
enum Sound {
	count, jump, bounce, rubber, gem, allGems, pickup, superJump, superSpeed, activate, timeTravel, gravity,
	bumper, explosion, trapdoor, denied, finish, outOfBounds
}
extern(C) void playSound(int sound, float volume, float pitch);
extern(C) void rollingSound(float speed); // 0 = silent

extern(C) void uiAddLevel(int index, string name, string description, int theme, float parTime, float goldTime);
extern(C) void uiMessage(string text); // big, disappears by itself
extern(C) void uiHint(string text); // stays until the next one
extern(C) void uiHud(float clock, int frozen, int gems, int gemCount, int powerup, int activePowerup, float activeTime);
extern(C) void uiResult(float time);
