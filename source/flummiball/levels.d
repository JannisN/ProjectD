module flummiball.levels;

// All levels. Coordinates: x = right, y = up, f = forward. The ball starts looking forward.
// Rules of thumb: at full speed (15) a jump is 11 long, from a short run-up about 6, and 1.4 high.

import flummiball.math;
import flummiball.level;

enum Theme { day, sunset, night }

struct LevelInfo {
	string name;
	string description;
	Theme theme;
	float parTime, goldTime; // seconds
}

immutable LevelInfo[] levels = [
	LevelInfo("First Roll", "Get to the finish. That's it.", Theme.day, 30, 8),
	LevelInfo("Mind the Gap", "The floor is optional. Jumping is not.", Theme.day, 35, 11.5),
	LevelInfo("Gem Garden", "Collect every gem before you finish.", Theme.day, 60, 24),
	LevelInfo("Power Trip", "One jump up, one very long jump across.", Theme.day, 35, 12),
	LevelInfo("Cold Feet", "Steer early. Brake earlier.", Theme.sunset, 50, 19),
	LevelInfo("Rush Hour", "Everything moves. Wait for your ride.", Theme.sunset, 75, 33),
	LevelInfo("Pinball", "You are the ball.", Theme.sunset, 60, 18),
	LevelInfo("Half Pipe", "Gems on both walls. Keep the swing.", Theme.sunset, 40, 12.5),
	LevelInfo("Loop the Loop", "Speed keeps you on the ceiling.", Theme.night, 30, 9.5),
	LevelInfo("Copter Canyon", "Light as a feather, for five seconds.", Theme.night, 60, 18),
	LevelInfo("Which Way Is Up", "Walls are floors. Ceilings, too.", Theme.night, 40, 12),
	LevelInfo("The Long Way Down", "Everything you learned, in one go.", Theme.night, 90, 32),
];

// in the order of levels (function pointers in a table would need type information that object.d does not have)
private alias builders = AliasSeq!(firstRoll, mindTheGap, gemGarden, powerTrip, coldFeet, rushHour,
	pinball, halfPipeLevel, loopTheLoop, copterCanyon, whichWayIsUp, theLongWayDown);
static assert(builders.length == levels.length);

void loadLevel(int index) {
	beginLevel();
	static foreach (int i, build; builders) {
		if (index == i) build();
	}
	endLevel();
}

private void firstRoll() {
	block(-3, 3, -3, 14, 0);
	ramp(-3, 3, 14, 0, 23, -3);
	block(-3, 3, 23, 31, -3);
	arc(9, 31, 9, 6, 180, 90, -3, -3);
	arcRail(9, 31, 12.2, 180, 90, -3, -3);
	block(9, 16, 37, 43, -3);
	rampX(37, 43, 16, -3, 22, -1.5);
	block(22, 32, 36, 44, -1.5);
	start(0, 0, 0);
	finish(at(28, -1.5, 40));
	hint(0, 0, 0, 4, "Roll with W A S D and look around with the mouse.");
	hint(0, -3, 26, 5, "The ball needs time to turn. Look where you want to go.");
	hint(12, -3, 40, 5, "Roll onto the glowing pad to finish.");
}

private void mindTheGap() {
	block(-3, 3, -3, 9, 0);
	block(-3, 3, 12, 20, 0);
	block(-2.5, 2.5, 24, 30, 0);
	block(-2.5, 2.5, 30, 36, 1);
	block(-2.5, 2.5, 39, 45, 1.6);
	block(-10, -4.5, 39, 45, 2.4);
	block(-10, -4.5, 48, 54, 3);
	// two ways: jump down, or the ramp around
	block(-11, -3.5, 59, 68, 1);
	rampX(49, 53, -4.5, 3, 2, 2);
	block(2, 6, 49, 62, 2);
	rampX(60, 64, -3.5, 1, 2, 2);
	start(0, 0, 0);
	finish(at(-7.25, 1, 64));
	hint(0, 0, 4, 5, "Jump with Space. Take a run-up.");
	hint(0, 0, 27, 4, "Hold Space and the ball jumps as soon as it touches the ground.");
	hint(-7, 3, 51, 4, "Jump ahead, or take the ramp on the right.");
}

private void gemGarden() {
	block(-10, 10, -4, 16, 0);
	block(-4, 4, 4, 12, 1);
	block(-2, 2, 6, 10, 1.9);
	// islands
	block(13, 18, 3, 8, 0.4);
	block(-18, -13, 6, 11, 0);
	block(-18, -14.5, 13, 17, 1.1);
	block(-3, 3, 19, 28, 0);
	block(-10, 10, 15.6, 16, 0.5, Surface.accent, 1.1);
	start(0, 0, 0);
	finish(at(0, 0, 25));
	gem(-8, 0, -2);
	gem(8, 0, -2);
	gem(8.5, 0, 14);
	gem(-8.5, 0, 14);
	gem(0, 1.9, 8);
	gem(15.5, 0.4, 5.5);
	gem(-15.5, 0, 8.5);
	gem(-16.3, 1.1, 15);
	powerup(ItemKind.timeTravel, 7, 0, 7);
	hint(0, 0, 0, 4, "Collect all gems, then find the finish behind the fence.");
	hint(7, 0, 7, 3, "Time Travel stops the clock for five seconds.");
}

private void powerTrip() {
	block(-4, 4, -3, 14, 0);
	block(-4, 4, 14, 26, 6, Surface.floor, 6.6);
	ramp(-4, 4, 26, 6, 33, 7.8);
	block(-6, 6, 56, 74, 3, Surface.sand);
	block(-6, 6, 74, 88, 3);
	rail(-6.4, -6, 56, 88, 3, 0.8);
	rail(6, 6.4, 56, 88, 3, 0.8);
	rail(-6.4, 6.4, 88, 88.4, 3, 1.2);
	start(0, 0, 0);
	finish(at(0, 3, 83));
	powerup(ItemKind.superJump, 0, 0, 5);
	powerup(ItemKind.superSpeed, 0, 6, 18);
	gem(-3, 0, 12);
	gem(3, 6, 24);
	gem(0, 3, 70);
	hint(0, 0, 4, 4, "Pick up the Super Jump. Use it with the left mouse button or E.");
	hint(0, 6, 18, 4, "Super Speed pushes you where you look. Line up with the ramp!");
}

private void coldFeet() {
	block(-3, 3, -3, 4, 0);
	block(-3, 3, 4, 24, 0, Surface.ice);
	arc(-9, 24, 9, 6, 0, 90, 0, 0, Surface.ice, 0.8);
	arcRail(-9, 24, 12.2, 0, 90, 0.1, 0.1, 0.9);
	block(-15, -9, 30, 36, 0);
	rampX(30, 36, -25, -3, -15, 0, Surface.ice);
	block(-31, -25, 30, 36, -3);
	rail(-31.4, -31, 30, 36, -3, 0.8);
	block(-29.4, -26.6, 36, 54, -3, Surface.ice);
	block(-32, -24, 54, 60, -3);
	block(-30, -26, 63, 76, -3, Surface.ice);
	block(-32, -24, 76, 85, -3);
	start(0, 0, 0);
	finish(at(-28, -3, 81));
	gem(-2, 0, 14);
	gem(2, 0, 22);
	gem(-12, 0, 33);
	gem(-28, -3, 45);
	gem(-28, -3, 70);
	hint(0, 0, 0, 4, "Ice has almost no grip. The ball spins, but hardly turns.");
	hint(-28, -3, 33, 3, "Stop here first and line up. The bridge is narrow.");
}

private void rushHour() {
	block(-3, 3, -3, 6, 0);
	block(-3, 3, 19, 26, 0);
	block(-3, 3, 26, 33, 6, Surface.floor, 1);
	block(3.2, 7.2, 26.2, 31, 6);
	block(-22, -16, 26, 33, 6);
	block(-22, -16, 50, 60, 6);
	start(0, 0, 0);
	finish(at(-19, 6, 56));
	gem(2, 0, 24);
	gem(2, 6, 31);
	gem(-20.5, 6, 31.5);
	gemAt(at(-19, 7.2, 41));
	powerup(ItemKind.timeTravel, -20.5, 6, 27.5);
	hint(0, 0, 2, 4, "Yellow platforms move. They carry you along.");
	mover(-2, 2, 6.2, 10.2, 0, 0, 0, 8.6, 7);
	mover(3.2, 7.2, 21, 26, 0, 0, 6, 0, 8);
	mover(-7.2, -3.2, 27.5, 31.5, 6, -8.6, 0, 0, 7);
	mover(-23, -19.2, 33.3, 37.8, 6, 3.8, 0, 0, 5);
	mover(-23, -19.2, 38.1, 42.6, 6, 3.8, 0, 0, 5, 0.5);
	mover(-21, -17, 43, 49.7, 6, 0, 2.5, 0, 6);
}

private void pinball() {
	block(-3, 3, -3, 5, 0);
	ramp(-9, 9, 5, 0, 45, -8);
	rail(-3.4, -3, -3, 5, 0);
	rail(3, 3.4, -3, 5, 0);
	ramp(-9.4, -9, 5, 1, 45, -7, Surface.accent, 1.6);
	ramp(9, 9.4, 5, 1, 45, -7, Surface.accent, 1.6);
	block(-9, 9, 45, 52, -8);
	rail(-9.4, -9, 45, 52, -8, 1);
	rail(9, 9.4, 45, 52, -8, 1);
	rail(-9, -2.5, 51.6, 52, -8, 1);
	rail(2.5, 9, 51.6, 52, -8, 1);
	block(-2.5, 2.5, 52, 60, -8);
	block(-4, 4, 60, 68, -8);
	start(0, 0, 0);
	finish(at(0, -8, 64));
	// height of the slope: -(f - 5) / 5
	foreach (row; 0 .. 5) {
		float f = 12 + row * 7;
		int count = row % 2 == 0 ? 4 : 3;
		foreach (i; 0 .. count) {
			bumper((i - (count - 1) / 2.0f) * 4.6f, -(f - 5) / 5, f);
		}
	}
	mine(-1.2, -8, 54.5);
	mine(1.4, -8, 57.5);
	gem(-7.5, -2.8, 19);
	gem(7.5, -2.8, 19);
	gem(0, -4.2, 26);
	gem(-7.5, -5.6, 33);
	gem(7.5, -5.6, 33);
	gem(0, -8, 48);
	hint(0, 0, 0, 4, "Bumpers kick. Mines do, too, only harder.");
}

// in the half pipe, angle: how far up the wall
private void wallGem(float angle, float f) {
	float a = radians(angle);
	Vec3 up = Vec3(-sinf(a), cosf(a), 0);
	gemAt(at(0, 6, f) - up * 5.5f, up);
}
private void halfPipeLevel() {
	block(-3, 3, -3, 6, 0.9);
	halfPipe(0, 0, 6, 56, 6, 82);
	block(-4, 4, 56, 66, -0.1);
	start(0, 0.9, 0);
	finish(at(0, -0.1, 62));
	wallGem(35, 14);
	wallGem(-48, 21);
	wallGem(55, 29);
	wallGem(-60, 37);
	wallGem(60, 45);
	wallGem(-35, 52);
	powerup(ItemKind.superSpeed, 0, 0, 25);
	mine(0, 0, 33);
	mine(0, 0, 49);
	hint(0, 0.9, 0, 4, "Swing from side to side to get up the walls.");
}

private void loopTheLoop() {
	block(-3, 3, -3, 24, 0);
	loop(0, 0, 24, 3.2, 5.4, 6.4);
	block(3.4, 9.4, 24, 38, 0);
	// jump through the second part
	ramp(3.4, 9.4, 38, 0, 44, 1.6);
	block(3.4, 9.4, 52, 80, 0);
	loop(6.4, 0, 80, 4, 5.4, -6.4);
	block(-3, 3, 80, 92, 0);
	block(-4, 4, 92, 102, 0);
	rail(-4, 4, 102, 102.4, 0, 1.2);
	start(0, 0, 0);
	finish(at(0, 0, 97));
	powerup(ItemKind.superSpeed, 0, 0, 10);
	powerup(ItemKind.superSpeed, 6.4, 0, 62);
	gem(6.4, 0, 34);
	gem(0, 0, 88);
	hint(0, 0, 8, 4, "Use Super Speed just before the loop, and keep pushing forward.");
}

private void copterCanyon() {
	block(-3, 3, -3, 12, 0);
	block(-4, 4, 40, 52, 0);
	block(-4, 4, 52, 60, 5, Surface.floor, 5.6);
	block(-3, 3, 78, 86, 5);
	block(-5, 5, 118, 132, 4);
	start(0, 0, 0);
	finish(at(0, 4, 127));
	powerup(ItemKind.gyrocopter, 0, 0, 6);
	gemAt(at(0, 5.4, 26));
	fan(0, 0.1, 48.5, at(0, 1, 0));
	gem(-3, 5, 58);
	hint(0, 0, 3, 4, "The Gyrocopter makes you light. Use it as you jump.");
	hint(0, 0, 44, 4, "Let the fan lift you up.");
	hint(0, 5, 57, 4, "Striped floors drop when touched. Don't stop.");
	powerup(ItemKind.gyrocopter, 0, 5, 81);
	gemAt(at(0, 10.5, 108));
	foreach (i; 0 .. 6) {
		float x = i % 2 == 0 ? -1.5 : 1.5;
		trapdoor(x - 2, x + 2, 60 + i * 3, 63 + i * 3, 5);
	}
}

private void whichWayIsUp() {
	block(-3, 3, -3, 20, 0);
	// wall in front, its side facing the start becomes the floor
	block(-3, 3, 20, 21, 21.6, Surface.floor, 22.2, Surface.floor);
	// ceiling, played on the lower side
	block(-3, 3, -16, 21, 22.6, Surface.floor, 1, Surface.floor);
	block(-4, 4, -26, -16, 22.6, Surface.floor, 1, Surface.floor);
	start(0, 0, 0);
	finish(at(0, 21.6, -22), Vec3(0, -1, 0));
	gravity(at(0, 0.5, 18.8), at(0, 0, -1));
	gem(2, 0, 10);
	gemAt(at(-2, 9, 19.5), at(0, 0, -1));
	gravity(at(0, 20.2, 19.4), Vec3(0, -1, 0));
	gemAt(at(2, 21.1, 6), Vec3(0, -1, 0));
	gemAt(at(-2, 21.1, -8), Vec3(0, -1, 0));
	hint(0, 0, 0, 4, "The arrow shows where up will be after you touch it.");
}

private void theLongWayDown() {
	block(-3, 3, -3, 8, 0);
	// spiral around a tower
	arc(-10, 8, 10, 5, 0, 540, 0, -14, Surface.floor, 0.5);
	arcRail(-10, 8, 12.7, 0, 540, 0.2, -13.8, 0.4);
	// leaves at x = -20, driving towards the start
	block(-23, -17, -4, 8, -14);
	block(-23, -17, -16, -7, -14, Surface.ice);
	block(-23, -17, -26, -19, -14);
	ramp(-23, -17, -38, -18, -26, -14);
	block(-25, -15, -54, -38, -18);
	rail(-25.4, -25, -54, -38, -18);
	rail(-15, -14.6, -54, -38, -18);
	block(-23, -17, -60, -54, -20, Surface.rubber);
	block(-23, -17, -72, -62, -17);
	block(-24, -16, -98, -86, -17);
	start(0, 0, 0);
	finish(at(-20, -17, -93));
	gem(0, 0, 6);
	gem(-10, -2.1, 18);
	gem(-10, -6.75, -2);
	gem(-20, -14, -11);
	bumper(-22, -18, -42);
	bumper(-18, -18, -42);
	bumper(-20, -18, -46);
	bumper(-23, -18, -49);
	bumper(-17, -18, -49);
	gem(-20, -18, -49);
	gem(-20, -17, -67);
	powerup(ItemKind.timeTravel, -20, -14, -23);
	hint(0, 0, 0, 4, "Lean into the spiral. The long way down is the only way.");
	hint(-20, -18, -52, 4, "The pink rubber throws you up. Drop onto it.");
	mover(-22, -18, -76.3, -72.3, -17, 0, 0, -9.4, 7);
}
