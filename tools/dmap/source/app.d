/// dmap: lists D modules with their structs, classes and methods.
module app;

import std.algorithm : any, canFind, filter, map, sort, startsWith;
import std.array : appender, array, join, replace, split;
import std.encoding : sanitize;
import std.file : DirEntry, dirEntries, exists, isDir, read, SpanMode, write;
import std.getopt : defaultGetoptPrinter, getopt;
import std.json : JSONValue;
import std.path : absolutePath, baseName, buildNormalizedPath, extension, relativePath, stripExtension;
import std.stdio : stderr, writefln, writeln;

import dparse.ast;
import dparse.formatter : format;
import dparse.lexer;
import dparse.parser : parseModule;
import dparse.rollback_allocator : RollbackAllocator;

struct Method
{
	string name;
	string signature;
	string kind; /// method, ctor, dtor, postblit
	string visibility;
	string condition; /// enclosing version / static if, empty if none
	string doc;
	size_t line;
}

struct Type
{
	string kind; /// struct, class, interface, union, mixin template, template
	string name;
	string[] bases;
	string visibility;
	string condition;
	string doc;
	size_t line;
	Method[] methods;
	Type[] types; /// nested types
}

struct ModuleInfo
{
	string name;
	string path;
	Type[] types;
	size_t errors;
	string firstError;
}

/// Turns an AST node back into a single line of D source.
string source(T)(const T node)
{
	if (node is null)
		return "";
	auto sink = appender!string;
	format(&sink, node);
	return sink.data.split.join(" ");
}

/// First paragraph of a ddoc comment.
string summary(string comment)
{
	string[] words;
	foreach (line; comment.split("\n"))
	{
		auto parts = line.split;
		if (parts.length == 0)
		{
			if (words.length)
				break;
			continue;
		}
		words ~= parts;
	}
	return words.join(" ");
}

/// Where the walker currently is.
struct Context
{
	string visibility = "public";
	string condition;
}

bool isVisibility(const Attribute a)
{
	if (a is null)
		return false;
	const t = a.attribute.type;
	return t == tok!"public" || t == tok!"private" || t == tok!"protected"
		|| t == tok!"package" || t == tok!"export";
}

string conditionText(const CompileCondition c)
{
	static string text(const Token t)
	{
		return t.text.length ? t.text : str(t.type);
	}

	if (c.versionCondition !is null)
		return "version(" ~ text(c.versionCondition.token) ~ ")";
	if (c.debugCondition !is null)
	{
		const id = text(c.debugCondition.identifierOrInteger);
		return id.length ? "debug(" ~ id ~ ")" : "debug";
	}
	if (c.staticIfCondition !is null)
		return "static if(" ~ source(c.staticIfCondition.assignExpression) ~ ")";
	return "";
}

/// Collects the types and methods among `declarations` into `owner`.
/// Functions outside of a struct, class etc. are not listed.
void walk(const Declaration[] declarations, ref Type owner, Context context, bool isModule)
{
	foreach (d; declarations)
	{
		if (d is null)
			continue;

		// "private:" applies to everything that follows in this list.
		if (d.attributeDeclaration !is null)
		{
			const a = d.attributeDeclaration.attribute;
			if (isVisibility(a))
				context.visibility = str(a.attribute.type);
			continue;
		}

		Context here = context;
		foreach (a; d.attributes)
			if (isVisibility(a))
				here.visibility = str(a.attribute.type);

		void addType(string kind, Token name, string extra, const Declaration[] members,
				string comment, const BaseClassList bases = null)
		{
			Type type = {
				kind: kind,
				name: name.text ~ extra,
				visibility: here.visibility,
				condition: here.condition,
				doc: summary(comment).idup,
				line: name.line,
			};
			if (bases !is null)
				type.bases = bases.items.map!(b => source(b)).array;
			walk(members, type, Context("public", here.condition), false);
			// Plain templates are only interesting if they contain something.
			if (kind != "template" || type.types.length)
				owner.types ~= type;
			else
				owner.methods ~= type.methods;
		}

		void addMethod(string kind, string name, string signature, string comment, size_t line)
		{
			if (isModule)
				return;
			owner.methods ~= Method(name.idup, signature, kind, here.visibility,
					here.condition, summary(comment).idup, line);
		}

		static const(Declaration)[] body_(const StructBody b)
		{
			return b is null ? null : b.declarations;
		}

		if (auto s = d.structDeclaration)
			addType("struct", s.name, source(s.templateParameters), body_(s.structBody), s.comment);
		else if (auto c = d.classDeclaration)
			addType("class", c.name, source(c.templateParameters), body_(c.structBody),
					c.comment, c.baseClassList);
		else if (auto i = d.interfaceDeclaration)
			addType("interface", i.name, source(i.templateParameters), body_(i.structBody),
					i.comment, i.baseClassList);
		else if (auto u = d.unionDeclaration)
		{
			// Members of an anonymous union belong to the enclosing type.
			if (u.name.text.length == 0)
				walk(body_(u.structBody), owner, here, isModule);
			else
				addType("union", u.name, source(u.templateParameters), body_(u.structBody), u.comment);
		}
		else if (auto m = d.mixinTemplateDeclaration)
		{
			auto t = m.templateDeclaration;
			addType("mixin template", t.name, source(t.templateParameters), t.declarations, t.comment);
		}
		else if (auto t = d.templateDeclaration)
			addType("template", t.name, source(t.templateParameters), t.declarations, t.comment);
		else if (auto f = d.functionDeclaration)
		{
			string[] parts;
			foreach (a; f.attributes)
				if (!isVisibility(a))
					parts ~= source(a);
			foreach (sc; f.storageClasses)
				parts ~= sc.token.type != tok!"" ? str(sc.token.type) : source(sc.atAttribute);
			if (f.hasAuto && !parts.canFind("auto"))
				parts ~= "auto";
			if (f.hasRef && !parts.canFind("ref"))
				parts ~= "ref";
			if (f.returnType !is null)
				parts ~= source(f.returnType);
			parts ~= f.name.text ~ source(f.templateParameters) ~ source(f.parameters);
			foreach (a; f.memberFunctionAttributes)
				parts ~= source(a);
			parts ~= source(f.constraint);
			// Attributes such as "static" sit on the Declaration.
			auto outer = d.attributes.filter!(a => !isVisibility(a)).map!(a => source(a)).array;
			addMethod("method", f.name.text, (outer ~ parts).filter!(p => p.length).array.join(" "),
					f.comment, f.name.line);
		}
		else if (auto c = d.constructor)
			addMethod("ctor", "this", "this" ~ source(c.templateParameters)
					~ (c.parameters is null ? "()" : source(c.parameters))
					~ (c.constraint is null ? "" : " " ~ source(c.constraint)), c.comment, c.line);
		else if (auto x = d.destructor)
			addMethod("dtor", "~this", "~this()", x.comment, x.line);
		else if (auto p = d.postblit)
			addMethod("postblit", "this(this)", "this(this)", "", p.line);
		else if (auto c = d.conditionalDeclaration)
		{
			const text = conditionText(c.compileCondition);
			Context inner = here;
			inner.condition = here.condition.length ? here.condition ~ " && " ~ text : text;
			walk(c.trueDeclarations, owner, inner, isModule);
			inner.condition = (here.condition.length ? here.condition ~ " && " : "") ~ "!" ~ text;
			walk(c.falseDeclarations, owner, inner, isModule);
		}
		else if (d.declarations.length)
			walk(d.declarations, owner, here, isModule); // "private { ... }" and friends
	}
}

ModuleInfo parseFile(string path, string shownPath)
{
	ModuleInfo info = {path: shownPath, name: path.baseName.stripExtension};

	LexerConfig config;
	config.fileName = path;
	auto cache = StringCache(StringCache.defaultBucketCount);
	// Stray non-UTF-8 bytes in comments would otherwise end up in the output.
	auto code = sanitize(cast(string) read(path));
	const tokens = getTokensForParser(cast(ubyte[]) code.dup, config, &cache);

	void onMessage(string, size_t line, size_t, string message, bool isError)
	{
		if (!isError)
			return;
		if (info.errors++ == 0)
		{
			import std.conv : to;

			info.firstError = "line " ~ line.to!string ~ ": " ~ message;
		}
	}

	RollbackAllocator allocator;
	const mod = parseModule(tokens, path, &allocator, &onMessage);

	if (mod.moduleDeclaration !is null)
		info.name = mod.moduleDeclaration.moduleName.identifiers.map!(t => t.text).join(".").idup;
	Type root;
	walk(mod.declarations, root, Context.init, true);
	info.types = root.types;
	return info;
}

/// Expands files and directories into a sorted list of .d / .di files.
string[] collect(string[] inputs, string[] excludes)
{
	bool[string] found;
	foreach (input; inputs)
	{
		if (!input.exists)
		{
			stderr.writeln("dmap: no such file or directory: ", input);
			continue;
		}
		string[] files = input.isDir
			? dirEntries(input, SpanMode.depth)
				.filter!(e => e.isFile && (e.name.extension == ".d" || e.name.extension == ".di"))
				.map!(e => e.name).array
			: [input];
		foreach (file; files)
		{
			const normal = file.buildNormalizedPath;
			if (!excludes.any!(x => normal.canFind(x)))
				found[normal] = true;
		}
	}
	auto result = found.keys;
	result.sort();
	return result;
}

void printType(const Type type, size_t depth)
{
	import std.range : repeat;

	const pad = ' '.repeat(depth * 2).array;
	writefln("%s%s %s%s", pad, type.kind, type.name,
			type.bases.length ? " : " ~ type.bases.join(", ") : "");
	foreach (m; type.methods)
		writefln("%s  %s", pad, m.signature);
	foreach (t; type.types)
		printType(t, depth + 1);
}

string page(const ModuleInfo[] modules)
{

	// "<" is escaped so that nothing in the sources can close the <script> tag.
	const json = toJson(modules).toString().replace("<", "\\u003c");
	return import("viewer.html").replace("/*DATA*/null", json);
}

/// Converts the collected data into JSON.
JSONValue toJson(T)(const T value)
{
	import std.traits : isArray, isSomeString;

	static if (isSomeString!T || is(T : const size_t))
		return JSONValue(value);
	else static if (isArray!T)
	{
		JSONValue[] items;
		foreach (item; value)
			items ~= toJson(item);
		return JSONValue(items);
	}
	else
	{
		JSONValue[string] object;
		static foreach (i, name; __traits(allMembers, T))
			static if (__traits(compiles, value.tupleof[i]))
				object[__traits(identifier, T.tupleof[i])] = toJson(value.tupleof[i]);
		return JSONValue(object);
	}
}

int main(string[] args)
{
	string output, jsonPath;
	string[] excludes;
	bool text, open;

	auto options = getopt(args,
			"o|output", "HTML file to write (default: dmap.html)", &output,
			"json", "also write the data as JSON to this file", &jsonPath,
			"text", "print the listing to the terminal instead of writing HTML", &text,
			"x|exclude", "skip paths containing this text (repeatable)", &excludes,
			"open", "open the HTML page in the default browser", &open);
	if (options.helpWanted)
	{
		defaultGetoptPrinter("Usage: dmap [options] [files or directories...]  (default: source)",
				options.options);
		return 0;
	}

	auto inputs = args[1 .. $];
	if (inputs.length == 0)
		inputs = ["source".exists ? "source" : "."];

	ModuleInfo[] modules;
	foreach (file; collect(inputs, excludes))
		modules ~= parseFile(file, file.absolutePath.buildNormalizedPath.relativePath);
	if (modules.length == 0)
	{
		stderr.writeln("dmap: no .d files found");
		return 1;
	}

	if (jsonPath.length)
		write(jsonPath, toJson(modules).toPrettyString);

	if (text)
	{
		foreach (m; modules)
		{
			writefln("%s  (%s)", m.name, m.path);
			foreach (t; m.types)
				printType(t, 1);
		}
	}
	else
	{
		if (output.length == 0)
			output = "dmap.html";
		write(output, page(modules));
		writefln("dmap: %s modules written to %s", modules.length, output);
		if (open)
		{
			import std.process : browse;

			browse(output.absolutePath);
		}
	}

	foreach (m; modules)
		if (m.errors)
			stderr.writefln("dmap: %s: %s parse error(s), listing may be incomplete (%s)",
					m.path, m.errors, m.firstError);
	return 0;
}
