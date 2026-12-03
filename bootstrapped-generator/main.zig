const warn = @import("std").debug.warn;
const std = @import("std");
const pb = @import("protobuf");
const plugin = @import("google/protobuf/compiler.pb.zig");
const descriptor = @import("google/protobuf.pb.zig");
const mem = std.mem;
const FullName = @import("./FullName.zig").FullName;

pub const std_options: std.Options = .{ .log_scope_levels = &[_]std.log.ScopeLevel{.{ .level = .warn, .scope = .zig_protobuf }} };

pub fn main() !void {
    var stdin_buf: [4096]u8 = undefined;
    const allocator = std.heap.smp_allocator;
    var threaded: std.Io.Threaded = .init(allocator, .{ .environ = .empty });
    const io = threaded.io();
    var stdin = std.Io.File.stdin().reader(io, &stdin_buf);

    const request: plugin.CodeGeneratorRequest = try .decode(
        &stdin.interface,
        allocator,
    );

    var ctx: GenerationContext = try .init(allocator, request);

    try ctx.processRequest(io, allocator);

    var stdout_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &stdout_buf);
    try ctx.res.encode(&stdout.interface, allocator);
    try stdout.interface.flush();
}

const GenerationContext = struct {
    req: plugin.CodeGeneratorRequest,
    res: plugin.CodeGeneratorResponse,

    /// map of known packages
    known_packages: std.StringHashMap(FullName),

    /// map of "package.fully.qualified.names" to output string lines
    fqn_lines: std.StringHashMap(std.ArrayList([]const u8)),

    /// map of package names to the references of the extensions they declare
    package_extensions: std.StringHashMap(std.ArrayList([]const u8)),

    /// map of package names to the entries of their `_file_options` declaration
    package_file_options: std.StringHashMap(std.ArrayList([]const u8)),

    /// map of ".package.fully.qualified.Name" to every message in the request
    messages: std.StringHashMap(descriptor.DescriptorProto),
    /// map of ".package.fully.qualified.Name" to every enum in the request
    enums: std.StringHashMap(descriptor.EnumDescriptorProto),
    /// map of "<extendee fqn>#<field number>" to every extension in the request
    extensions: std.StringHashMap(ExtensionInfo),
    preserve_unknown_fields: bool,
    /// Accept the in-development `edition = "UNSTABLE"`, whose features may
    /// change in any protobuf release. protoc also needs `--experimental_editions`.
    experimental_editions: bool,
    /// Paths of the options files (`options=<path>` parameters, one per
    /// file), read relative to the directory protoc runs in.
    options_paths: std.ArrayList([]const u8) = .empty,
    /// Options of the options files, by full field name ("pkg.Message.field").
    file_field_options: std.StringHashMap(FileFieldOptions),
    /// map of package names to the JSON converters that the fields of the
    /// package use: the `json_options` of its generated file.
    package_json_converters: std.StringHashMap(std.ArrayList(JsonConverter)),

    /// A `json_converter key=Module` line: the fields with `json_override=key`
    /// in the same options file are converted by the module imported as
    /// `Module`.
    const JsonConverter = struct {
        key: []const u8,
        module: []const u8,
    };

    /// Options that the options file sets on a field.
    const FileFieldOptions = struct {
        /// The options file that sets the options.
        path: []const u8,
        json_override: ?[]const u8 = null,
        /// Module of the `json_override` converter, declared in `path`.
        json_converter_module: ?[]const u8 = null,
        /// Whether a generated field has this name. Options of fields that
        /// do not exist are reported, as a misspelled name would else be
        /// ignored.
        used: bool = false,
    };

    /// Helper struct for working with SourceCodeInfo
    const SourceCodeInfo = struct {
        /// Appends a comment as doc-comment lines (///) to the output
        fn appendComment(allocator: std.mem.Allocator, lines: *std.ArrayList([]const u8), raw_comment: []const u8) !void {
            // Trim trailing newlines from the comment first
            var trimmed = raw_comment;
            while (trimmed.len > 0 and trimmed[trimmed.len - 1] == '\n') {
                trimmed = trimmed[0 .. trimmed.len - 1];
            }

            var comment_lines = std.mem.splitScalar(u8, trimmed, '\n');

            while (comment_lines.next()) |comment_line| {
                // Strip leading forward slashes that protobuf includes from the source
                var line = comment_line;
                while (line.len > 0 and (line[0] == '/' or line[0] == ' ')) {
                    line = line[1..];
                }

                // Use /// for doc comments as per issue discussion
                try lines.append(allocator, try std.fmt.allocPrint(
                    allocator,
                    "/// {s}\n",
                    .{try sanitizeCommentLine(allocator, line)},
                ));
            }
        }

        /// Get source code location for an item in a repeated field
        fn getRepeatedFieldLocation(
            file: descriptor.FileDescriptorProto,
            root_path: []const i32,
            field_number: i32,
            index: usize,
        ) ?descriptor.SourceCodeInfo.Location {
            const sci = file.source_code_info orelse return null;

            for (sci.location.items) |location| {
                const path = location.path.items;

                if (path.len != root_path.len + 2) continue;
                if (!std.mem.eql(i32, root_path, path[0..root_path.len]))
                    continue;

                const rem_path = path[root_path.len..];

                if (rem_path[0] != field_number) continue;
                if (rem_path[1] != @as(i32, @intCast(index))) continue;

                return location;
            }

            return null;
        }
    };

    pub fn init(allocator: std.mem.Allocator, request: plugin.CodeGeneratorRequest) !GenerationContext {
        var ctx: GenerationContext = .{
            .req = request,
            .res = .{},
            .known_packages = .init(allocator),
            .fqn_lines = .init(allocator),
            .package_extensions = .init(allocator),
            .package_file_options = .init(allocator),
            .messages = .init(allocator),
            .enums = .init(allocator),
            .extensions = .init(allocator),
            .preserve_unknown_fields = false,
            .experimental_editions = false,
            .file_field_options = .init(allocator),
            .package_json_converters = .init(allocator),
        };

        try ctx.parseParameter(allocator);
        return ctx;
    }

    fn parseParameter(self: *GenerationContext, allocator: std.mem.Allocator) !void {
        const parameter = self.req.parameter orelse return;

        var params = std.mem.splitScalar(u8, parameter, ',');
        while (params.next()) |param| {
            if (param.len == 0) continue;

            if (std.mem.eql(u8, param, "preserve_unknown_fields") or
                std.mem.eql(u8, param, "preserve_unknown_fields=true"))
            {
                self.preserve_unknown_fields = true;
                continue;
            }

            if (std.mem.eql(u8, param, "preserve_unknown_fields=false")) {
                self.preserve_unknown_fields = false;
                continue;
            }

            if (std.mem.eql(u8, param, "experimental_editions") or
                std.mem.eql(u8, param, "experimental_editions=true"))
            {
                self.experimental_editions = true;
                continue;
            }

            if (std.mem.eql(u8, param, "experimental_editions=false")) {
                self.experimental_editions = false;
                continue;
            }

            if (std.mem.startsWith(u8, param, "options=")) {
                try self.options_paths.append(allocator, param["options=".len..]);
                continue;
            }

            self.res.@"error" = try std.fmt.allocPrint(
                allocator,
                "unsupported protoc-gen-zig parameter: {s}",
                .{param},
            );
            return;
        }
    }

    /// Newest edition accepted: edition 2026, or the unstable edition with
    /// `experimental_editions`. The unstable edition has no feature defaults
    /// of its own, so it resolves like the newest edition.
    fn maximumEdition(self: *const GenerationContext) descriptor.Edition {
        return if (self.experimental_editions) .EDITION_UNSTABLE else maximum_edition;
    }

    /// Reads the options file, if there is one. A line is either a JSON
    /// converter, `json_converter key=Module`, or a full field name followed
    /// by `key=value` options; `#` starts a comment:
    ///
    ///     # bytes written as hex in JSON, by the module imported as "Hex"
    ///     json_converter hex=Hex
    ///     my.pkg.Message.field json_override=hex
    fn loadOptionsFiles(self: *GenerationContext, io: std.Io, allocator: std.mem.Allocator) !void {
        for (self.options_paths.items) |path| {
            try self.loadOptionsFile(io, allocator, path);
            if (self.res.@"error" != null) return;
        }
    }

    /// Reads one options file. Its `json_converter` keys only apply to its
    /// own fields: another options file may give a key another module.
    fn loadOptionsFile(self: *GenerationContext, io: std.Io, allocator: std.mem.Allocator, path: []const u8) !void {
        var json_converters: std.ArrayList(JsonConverter) = .empty;
        var fields: std.ArrayList([]const u8) = .empty;
        const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20)) catch |err| {
            self.res.@"error" = try std.fmt.allocPrint(allocator, "cannot read the options file {s}: {t}", .{ path, err });
            return;
        };
        var lines = std.mem.splitScalar(u8, content, '\n');
        var line_number: usize = 0;
        while (lines.next()) |raw_line| {
            line_number += 1;
            const line = if (std.mem.indexOfScalar(u8, raw_line, '#')) |i| raw_line[0..i] else raw_line;
            var words = std.mem.tokenizeAny(u8, line, " \t\r");
            const first = words.next() orelse continue;

            if (std.mem.eql(u8, first, "json_converter")) {
                const word = words.next() orelse "";
                const eq = std.mem.indexOfScalar(u8, word, '=');
                if (eq == null or words.next() != null) {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: expected json_converter key=Module", .{ path, line_number });
                    return;
                }
                const key = word[0..eq.?];
                const module = word[eq.? + 1 ..];
                // The key names a field of `json_options.converters`.
                if (!isIdentifier(key)) {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: the key of a json_converter must be an identifier, found '{s}'", .{ path, line_number, key });
                    return;
                }
                // The module is written in a string literal: `@import("Module")`.
                if (module.len == 0 or std.mem.indexOfAny(u8, module, "\"\\") != null) {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: invalid module name '{s}'", .{ path, line_number, module });
                    return;
                }
                for (json_converters.items) |c| if (std.mem.eql(u8, c.key, key)) {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: json_converter {s} is already declared", .{ path, line_number, key });
                    return;
                };
                try json_converters.append(allocator, .{ .key = key, .module = module });
                continue;
            }

            const field_name = first;
            const entry = try self.file_field_options.getOrPut(field_name);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .path = path };
                try fields.append(allocator, field_name);
            } else if (!std.mem.eql(u8, entry.value_ptr.path, path)) {
                self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: {s} already has options in {s}", .{ path, line_number, field_name, entry.value_ptr.path });
                return;
            }
            var any = false;
            while (words.next()) |word| {
                any = true;
                const eq = std.mem.indexOfScalar(u8, word, '=') orelse {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: expected key=value, found '{s}'", .{ path, line_number, word });
                    return;
                };
                const key = word[0..eq];
                const value = word[eq + 1 ..];
                if (std.mem.eql(u8, key, "json_override")) {
                    // The value names a json_converter, checked below.
                    if (!isIdentifier(value)) {
                        self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: json_override must be an identifier, found '{s}'", .{ path, line_number, value });
                        return;
                    }
                    entry.value_ptr.json_override = value;
                } else {
                    self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: unknown option '{s}'", .{ path, line_number, key });
                    return;
                }
            }
            if (!any) {
                self.res.@"error" = try std.fmt.allocPrint(allocator, "{s}:{d}: no option for {s}", .{ path, line_number, field_name });
                return;
            }
        }

        // Every json_override names a converter of the same file, which may
        // be declared after the fields that use it.
        for (fields.items) |field_name| {
            const options = self.file_field_options.getPtr(field_name).?;
            const key = options.json_override orelse continue;
            for (json_converters.items) |c| {
                if (std.mem.eql(u8, c.key, key)) {
                    options.json_converter_module = c.module;
                    break;
                }
            } else {
                self.res.@"error" = try std.fmt.allocPrint(allocator, "options file {s}: {s} has json_override={s}, and no line `json_converter {s}=<module>` declares it", .{ path, field_name, key, key });
                return;
            }
        }
    }

    /// The `json_options` declaration of a generated file: the JSON converters
    /// that its fields use, given by its generated methods to `protobuf.json`.
    fn jsonOptionsDeclaration(allocator: std.mem.Allocator, json_converters: []const JsonConverter) ![]const u8 {
        var converters: std.ArrayList(u8) = .empty;
        for (json_converters, 0..) |c, i| {
            try converters.appendSlice(allocator, if (i == 0) " " else ", ");
            try converters.appendSlice(allocator, try std.fmt.allocPrint(allocator, ".{s} = @import(\"{s}\")", .{ c.key, c.module }));
        }
        if (json_converters.len > 0) try converters.append(allocator, ' ');
        return std.fmt.allocPrint(allocator, "const json_options = .{{ .converters = .{{{s}}} }};\n", .{converters.items});
    }

    fn isIdentifier(s: []const u8) bool {
        if (s.len == 0 or std.ascii.isDigit(s[0])) return false;
        for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
        return true;
    }

    /// Reports the options of the options file that name no generated field.
    fn checkOptionsFileUsed(self: *GenerationContext, allocator: std.mem.Allocator) !void {
        var it = self.file_field_options.iterator();
        while (it.next()) |entry| {
            if (!entry.value_ptr.used) {
                self.res.@"error" = try std.fmt.allocPrint(allocator, "options file {s}: no field named {s} in the generated files", .{ entry.value_ptr.path, entry.key_ptr.* });
                return;
            }
        }
    }

    pub fn processRequest(self: *GenerationContext, io: std.Io, allocator: std.mem.Allocator) !void {
        if (self.res.@"error" != null) return;
        try self.loadOptionsFiles(io, allocator);
        if (self.res.@"error" != null) return;

        for (self.req.proto_file.items) |file| {
            const t: descriptor.FileDescriptorProto = file;

            if (t.package) |package| {
                try self.known_packages.put(package, FullName{ .buf = package });
            } else {
                self.res.@"error" = try std.fmt.allocPrint(
                    allocator,
                    "ERROR Package directive missing in {s}\n",
                    .{file.name.?},
                );
                return;
            }
        }

        for (self.req.proto_file.items) |file| {
            const edition = @backingInt(fileEdition(file));
            if (edition < @backingInt(minimum_edition) or edition > @backingInt(self.maximumEdition())) {
                self.res.@"error" = try std.fmt.allocPrint(
                    allocator,
                    "ERROR unsupported edition {} in {s}\n",
                    .{ edition, file.name.? },
                );
                return;
            }
            const prefix = try std.mem.concat(allocator, u8, &.{ ".", file.package.? });
            try self.indexMessages(allocator, prefix, file.message_type);
            try self.indexEnums(allocator, prefix, file.enum_type);
            try self.indexExtensions(allocator, prefix, file.extension);
        }

        for (self.req.proto_file.items) |file| {
            const t: descriptor.FileDescriptorProto = file;

            const name = FullName{ .buf = t.package.? };

            try self.printFileDeclarations(io, allocator, name, file);
        }

        try self.checkOptionsFileUsed(allocator);
        if (self.res.@"error" != null) return;

        var it = self.fqn_lines.iterator();
        while (it.next()) |entry| {
            var ret: plugin.CodeGeneratorResponse.File = .{};
            var name_buf: [std.fs.max_path_bytes]u8 = undefined;

            ret.name = try allocator.dupe(u8, packageToFileName(entry.key_ptr.*, &name_buf));
            ret.content = try std.mem.concat(allocator, u8, entry.value_ptr.*.items);
            // Only the converters that the fields of the file use: a module
            // compiling the file needs to provide no other.
            const json_converters = if (self.package_json_converters.get(entry.key_ptr.*)) |list| list.items else &.{};
            ret.content = try std.mem.replaceOwned(
                u8,
                allocator,
                ret.content.?,
                "const fd = protobuf.fd;\n",
                try std.mem.concat(allocator, u8, &.{ "const fd = protobuf.fd;\n", try jsonOptionsDeclaration(allocator, json_converters) }),
            );
            if (try self.packageExtensionsDeclaration(allocator, entry.key_ptr.*)) |declaration| {
                ret.content = try std.mem.concat(allocator, u8, &.{ ret.content.?, declaration });
            }
            // Files sharing a package share its output, so their options are
            // listed by file name.
            if (self.package_file_options.get(entry.key_ptr.*)) |file_options| {
                ret.content = try std.mem.concat(allocator, u8, &.{
                    ret.content.?,
                    "\n/// Options of the files of this package that have some\n/// (`google.protobuf.FileOptions`), by file name.\npub const _file_options = .{\n",
                    try std.mem.concat(allocator, u8, file_options.items),
                    "};\n",
                });
            }
            // Only files with fields using non-default features need `fdf`.
            if (std.mem.indexOf(u8, ret.content.?, "fdf(") != null) {
                ret.content = try std.mem.replaceOwned(
                    u8,
                    allocator,
                    ret.content.?,
                    "const fd = protobuf.fd;\n",
                    "const fd = protobuf.fd;\nconst fdf = protobuf.fdf;\n",
                );
            }
            // Only files with fields given options by the options file need `fdo`.
            if (std.mem.indexOf(u8, ret.content.?, "fdo(") != null) {
                ret.content = try std.mem.replaceOwned(
                    u8,
                    allocator,
                    ret.content.?,
                    "const fd = protobuf.fd;\n",
                    "const fd = protobuf.fd;\nconst fdo = protobuf.fdo;\n",
                );
            }

            try self.res.file.append(allocator, ret);
        }

        self.res.supported_features =
            @backingInt(plugin.CodeGeneratorResponse.Feature.FEATURE_PROTO3_OPTIONAL) |
            @backingInt(plugin.CodeGeneratorResponse.Feature.FEATURE_SUPPORTS_EDITIONS);
        self.res.minimum_edition = @backingInt(minimum_edition);
        self.res.maximum_edition = @backingInt(self.maximumEdition());
    }

    /// Records `messages` and their nested messages, keyed by their fully
    /// qualified name as used in `FieldDescriptorProto.type_name`.
    fn indexMessages(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        prefix: []const u8,
        messages: std.ArrayList(descriptor.DescriptorProto),
    ) !void {
        for (messages.items) |m| {
            const name = try std.mem.concat(allocator, u8, &.{ prefix, ".", m.name.? });
            try self.messages.put(name, m);
            try self.indexMessages(allocator, name, m.nested_type);
            try self.indexEnums(allocator, name, m.enum_type);
            try self.indexExtensions(allocator, name, m.extension);
        }
    }

    /// An extension of the request, used to decode custom options.
    const ExtensionInfo = struct {
        field: descriptor.FieldDescriptorProto,
        /// Fully qualified name, without the leading dot.
        full_name: []const u8,
    };

    /// Records `extensions`, keyed by extendee and field number.
    fn indexExtensions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        prefix: []const u8,
        extensions: std.ArrayList(descriptor.FieldDescriptorProto),
    ) !void {
        for (extensions.items) |ext| {
            const key = try std.fmt.allocPrint(allocator, "{s}#{?d}", .{ ext.extendee.?, ext.number });
            try self.extensions.put(key, .{
                .field = ext,
                .full_name = try std.mem.concat(allocator, u8, &.{ prefix[1..], ".", ext.name.? }),
            });
        }
    }

    /// Records `enums`, keyed by their fully qualified name as used in
    /// `FieldDescriptorProto.type_name`.
    fn indexEnums(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        prefix: []const u8,
        enums: std.ArrayList(descriptor.EnumDescriptorProto),
    ) !void {
        for (enums.items) |e| {
            const name = try std.mem.concat(allocator, u8, &.{ prefix, ".", e.name.? });
            try self.enums.put(name, e);
        }
    }

    /// Whether `field` of `message` is a submessage encoded as a group. Map
    /// fields and the fields of map entries are always length-prefixed.
    fn isDelimited(
        self: *GenerationContext,
        message: descriptor.DescriptorProto,
        field: descriptor.FieldDescriptorProto,
        features: Features,
    ) bool {
        const t = field.type orelse return false;
        if (t != .TYPE_MESSAGE and t != .TYPE_GROUP) return false;
        if (features.message_encoding != .DELIMITED) return false;
        if (isMapEntry(message)) return false;
        if (field.type_name) |type_name| {
            if (self.messages.get(type_name)) |target| {
                if (isMapEntry(target)) return false;
            }
        }
        return true;
    }

    fn getOutputLines(self: *GenerationContext, io: std.Io, allocator: std.mem.Allocator, name: FullName) !*std.ArrayList([]const u8) {
        const entry = try self.fqn_lines.getOrPut(name.buf);

        if (!entry.found_existing) {
            var lines: std.ArrayList([]const u8) = .empty;

            try lines.append(allocator, try std.fmt.allocPrint(allocator,
                \\// Code generated by protoc-gen-zig
                \\ ///! package {s}
                \\const std = @import("std");
                \\
                \\const protobuf = @import("protobuf");
                \\const fd = protobuf.fd;
                \\
            , .{name.buf}));

            // collect all imports from all files sharing the same package
            var importedPackages: std.StringHashMap(bool) = .init(allocator);

            for (self.req.proto_file.items) |file| {
                if (name.eqlString(file.package.?)) {
                    for (file.dependency.items) |dep| {
                        for (self.req.proto_file.items, 0..) |item, index| {
                            if (std.mem.eql(u8, dep, item.name.?)) {
                                var is_public_dep: bool = false;

                                // find whether an import is marked as public
                                for (file.public_dependency.items) |public_dep| {
                                    if (public_dep == index) {
                                        is_public_dep = true;
                                    }
                                }

                                try importedPackages.put(item.package.?, is_public_dep);
                            }
                        }
                    }
                }
            }

            var it = importedPackages.iterator();
            while (it.next()) |package| {
                if (!std.mem.eql(u8, package.key_ptr.*, name.buf)) {
                    try lines.append(
                        allocator,
                        try std.fmt.allocPrint(
                            allocator,
                            "/// import package {s}\n",
                            .{package.key_ptr.*},
                        ),
                    );

                    const optional_pub_directive: []const u8 = if (package.value_ptr.*) "pub const" else "const";

                    try lines.append(allocator, try std.fmt.allocPrint(
                        allocator,
                        "{s} {!s} = @import(\"{!s}\");\n",
                        .{
                            optional_pub_directive,
                            importAlias(allocator, package.key_ptr.*),
                            resolvePath(io, allocator, name.buf, package.key_ptr.*),
                        },
                    ));
                }
            }

            entry.value_ptr.* = lines;
        }

        return entry.value_ptr;
    }

    /// resolves an import path from the file A relative to B
    fn resolvePath(io: std.Io, allocator: std.mem.Allocator, a: []const u8, b: []const u8) ![]const u8 {
        var a_path_buf: [std.fs.max_path_bytes]u8 = undefined;
        var b_path_buf: [std.fs.max_path_bytes]u8 = undefined;

        const aPath = std.fs.path.dirname(packageToFileName(a, &a_path_buf)) orelse "";
        const bPath = packageToFileName(b, &b_path_buf);

        // Get actual current working directory
        const cwd = try std.process.currentPathAlloc(io, allocator);
        defer allocator.free(cwd);

        // to resolve some escaping oddities, the windows path separator is canonicalized to /
        const resolvedRelativePath = try std.fs.path.relative(allocator, cwd, null, aPath, bPath);
        return std.mem.replaceOwned(u8, allocator, resolvedRelativePath, "\\", "/");
    }

    pub fn printFileDeclarations(
        self: *GenerationContext,
        io: std.Io,
        allocator: std.mem.Allocator,
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
    ) !void {
        const lines = try self.getOutputLines(io, allocator, fqn);

        // For file-level elements, root_path is empty
        const file_root_path: []const i32 = &.{};
        const file_features: Features = .forFile(file);
        // Field number 5 for enum_type in FileDescriptorProto
        try self.generateEnums(allocator, lines, fqn, file, file.enum_type, file_root_path, 5, file_features);
        // Field number 4 for message_type in FileDescriptorProto
        try self.generateMessages(allocator, lines, fqn, file, null, file.message_type, file_root_path, 4, file_features);
        try self.generateExtensions(allocator, lines, fqn, file, file.extension, file_features);
        try self.recordFileOptions(allocator, file);
        // Field number 6 for service in FileDescriptorProto
        try self.generateServices(allocator, lines, fqn, file, file.service, file_root_path, 6);
    }

    // WKT FQNs that are re-exported from protobuf.wkt instead of being generated inline.
    const wkt_message_fqns = [_][]const u8{
        "google.protobuf.Any",
        "google.protobuf.Duration",
        "google.protobuf.Empty",
        "google.protobuf.FieldMask",
        "google.protobuf.Struct",
        "google.protobuf.Value",
        "google.protobuf.ListValue",
        "google.protobuf.Timestamp",
        "google.protobuf.DoubleValue",
        "google.protobuf.FloatValue",
        "google.protobuf.Int64Value",
        "google.protobuf.UInt64Value",
        "google.protobuf.Int32Value",
        "google.protobuf.UInt32Value",
        "google.protobuf.BoolValue",
        "google.protobuf.StringValue",
        "google.protobuf.BytesValue",
    };
    const wkt_enum_fqns = [_][]const u8{
        "google.protobuf.NullValue",
    };

    fn isWktMessage(fqn: FullName) bool {
        for (wkt_message_fqns) |wkt_fqn| {
            if (std.mem.eql(u8, fqn.buf, wkt_fqn)) return true;
            // Also skip nested types inside WKT messages (e.g. Struct.FieldsEntry)
            if (std.mem.startsWith(u8, fqn.buf, wkt_fqn) and
                fqn.buf.len > wkt_fqn.len and
                fqn.buf[wkt_fqn.len] == '.')
                return true;
        }
        return false;
    }

    fn isWktEnum(fqn: FullName, name: []const u8) bool {
        const full = std.mem.concat(std.heap.page_allocator, u8, &.{ fqn.buf, ".", name }) catch return false;
        defer std.heap.page_allocator.free(full);
        for (wkt_enum_fqns) |wkt_fqn| {
            if (std.mem.eql(u8, full, wkt_fqn)) return true;
        }
        return false;
    }

    fn generateEnums(
        ctx: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        enums: std.ArrayList(descriptor.EnumDescriptorProto),
        root_path: []const i32,
        enum_field_number: i32,
        scope_features: Features,
    ) !void {
        for (enums.items, 0..) |theEnum, enum_i| {
            const e: descriptor.EnumDescriptorProto = theEnum;

            try lines.append(allocator, "\n");

            // WKT enums are re-exported from protobuf.wkt
            if (isWktEnum(fqn, e.name.?)) {
                try lines.append(
                    allocator,
                    try std.fmt.allocPrint(allocator, "pub const {s} = protobuf.wkt.{s};\n", .{ e.name.?, e.name.? }),
                );
                continue;
            }

            // Add leading comment if available
            if (SourceCodeInfo.getRepeatedFieldLocation(
                file,
                root_path,
                enum_field_number,
                enum_i,
            )) |loc| {
                if (loc.leading_comments) |leading_comments| {
                    try SourceCodeInfo.appendComment(allocator, lines, leading_comments);
                }
            }

            const allow_alias = if (e.options) |options| options.allow_alias orelse false else false;

            try lines.append(
                allocator,
                try std.fmt.allocPrint(allocator, "pub const {f} = enum(i32) {{\n", .{std.zig.fmtId(e.name.?)}),
            );

            for (e.value.items, 0..) |elem, elem_i| {
                if (allow_alias and hasPreviousEnumNumber(e.value.items[0..elem_i], elem.number orelse 0)) {
                    continue;
                }

                try lines.append(
                    allocator,
                    try std.fmt.allocPrint(allocator, "   {f} = {},\n", .{ std.zig.fmtIdP(elem.name.?), elem.number orelse 0 }),
                );
            }

            // Open enums accept any value. Closed enums are exhaustive: values
            // matching no enumerator are decoded as unknown fields instead.
            const enum_features = scope_features.merge(if (e.options) |o| o.features else null);
            if (enum_features.enum_type == .OPEN) {
                try lines.append(allocator, "    _,\n");
            }
            if (allow_alias and hasEnumAliases(e)) {
                try lines.append(allocator,
                    \\    // allow_alias = true: these additional names also map to an emitted enum value.
                    \\    pub const _json_aliases = &[_]struct { name: []const u8, value: i32 }{
                );
                for (e.value.items, 0..) |elem, elem_i| {
                    const number = elem.number orelse 0;
                    if (!hasPreviousEnumNumber(e.value.items[0..elem_i], number)) continue;
                    try lines.append(
                        allocator,
                        try std.fmt.allocPrint(allocator, "        .{{ .name = \"{s}\", .value = {} }},\n", .{ elem.name.?, number }),
                    );
                }
                try lines.append(allocator,
                    \\    };
                    \\
                );
            }
            try ctx.generateEnumOptions(allocator, lines, file, e);
            try lines.append(allocator, "};\n\n");
        }
    }

    fn hasPreviousEnumNumber(values: []const descriptor.EnumValueDescriptorProto, number: i32) bool {
        for (values) |value| {
            if ((value.number orelse 0) == number) return true;
        }
        return false;
    }

    fn hasEnumAliases(e: descriptor.EnumDescriptorProto) bool {
        for (e.value.items, 0..) |elem, elem_i| {
            if (hasPreviousEnumNumber(e.value.items[0..elem_i], elem.number orelse 0)) return true;
        }
        return false;
    }

    fn escapeName(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
        if (std.zig.Token.keywords.get(name)) |_|
            return try std.fmt.allocPrint(allocator, "@\"{s}\"", .{name})
        else
            return name;
    }

    fn fieldTypeFqn(
        ctx: *GenerationContext,
        allocator: std.mem.Allocator,
        parentFqn: FullName,
        file: descriptor.FileDescriptorProto,
        field: descriptor.FieldDescriptorProto,
    ) ![]const u8 {
        if (field.type_name) |typeName| {
            const fullTypeName = FullName{ .buf = typeName[1..] };
            if (fullTypeName.parent()) |parent| {
                if (parent.eql(parentFqn)) {
                    const diff_idx = std.mem.indexOfDiff(
                        u8,
                        fullTypeName.buf,
                        file.package.?,
                    ).?;
                    return try escapePath(allocator, fullTypeName.buf[diff_idx + 1 ..]);
                }
                if (parent.eql(FullName{ .buf = file.package.? })) {
                    return try escapePath(allocator, fullTypeName.name().buf);
                }
            }

            var parent: ?FullName = fullTypeName.parent();
            const filePackage = FullName{ .buf = file.package.? };

            // iterate parents until we find a parent that matches the known_packages
            while (parent != null) {
                var it = ctx.known_packages.valueIterator();

                while (it.next()) |value| {

                    // it is in current package, return full name
                    if (filePackage.eql(parent.?)) {
                        const name = fullTypeName.buf[parent.?.buf.len + 1 ..];
                        return try escapePath(allocator, name);
                    }

                    // it is in different package. return fully qualified name including accessor
                    if (value.eql(parent.?)) {
                        const prop = try importAlias(allocator, parent.?.buf);
                        const name = try escapePath(allocator, fullTypeName.buf[parent.?.buf.len + 1 ..]);
                        return try std.fmt.allocPrint(allocator, "{s}.{s}", .{ prop, name });
                    }
                }

                parent = parent.?.parent();
            }

            std.debug.print("Unknown type: {s} from {s} in {s}\n", .{ fullTypeName.buf, parentFqn.buf, file.package.? });

            return try escapeFqn(allocator, field.type_name.?);
        }
        @panic("field has no type");
    }

    /// How the type of a field is used in the generated code.
    const TypeUse = enum {
        /// A field of a message struct, optional when it has presence.
        field,
        /// A member of a oneof union, present when active.
        oneof_member,
        /// A value stored apart from any message: an extension value or a
        /// default.
        value,
    };

    /// Whether the singular message field `field` of the message `fqn` must
    /// hold its message through a pointer, so that the message does not
    /// contain itself: when its type is the message itself or encloses it,
    /// or holds it in turn through singular or oneof fields, however deep.
    /// Repeated fields and maps store their elements apart, and fields of
    /// the first kind are pointers already, so they do not count.
    fn needsPointer(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        fqn: FullName,
        field: descriptor.FieldDescriptorProto,
    ) !bool {
        const type_name = field.type_name orelse return false;
        const dep_name = type_name[1..]; // Remove leading dot
        if (std.mem.eql(u8, dep_name, fqn.buf) or isAncestorFqn(dep_name, fqn.buf)) return true;

        // The messages held inline from `type_name`, each searched once.
        var reached: std.StringHashMapUnmanaged(void) = .empty;
        defer reached.deinit(allocator);
        var pending: std.ArrayList([]const u8) = .empty;
        defer pending.deinit(allocator);
        try reached.put(allocator, type_name, {});
        try pending.append(allocator, type_name);
        while (pending.pop()) |name| {
            const message = self.messages.get(name) orelse continue;
            for (message.field.items) |f| {
                if (isRepeated(f)) continue;
                const ft = f.type orelse continue;
                if (ft != .TYPE_MESSAGE and ft != .TYPE_GROUP) continue;
                const held = f.type_name orelse continue;
                if (std.mem.eql(u8, held, name) or isAncestorFqn(held[1..], name[1..])) continue;
                if (std.mem.eql(u8, held[1..], fqn.buf)) return true;
                const entry = try reached.getOrPut(allocator, held);
                if (!entry.found_existing) try pending.append(allocator, held);
            }
        }
        return false;
    }

    fn getFieldType(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        field: descriptor.FieldDescriptorProto,
        features: Features,
        use: TypeUse,
    ) ![]const u8 {
        var prefix: []const u8 = "";
        var postfix: []const u8 = "";
        const repeated = isRepeated(field);
        const t = field.type.?;

        if (!repeated) {
            const is_message = t == .TYPE_MESSAGE or t == .TYPE_GROUP;
            switch (use) {
                // look for optional types
                .field => if (is_message) {
                    prefix = if (try self.needsPointer(allocator, fqn, field)) "?*" else "?";
                } else if (hasExplicitPresence(field, features)) {
                    prefix = "?";
                },
                .oneof_member => if (is_message and try self.needsPointer(allocator, fqn, field)) {
                    prefix = "*";
                },
                .value => {},
            }
        } else {
            prefix = "std.ArrayList(";
            postfix = ")";
        }

        const infix: []const u8 = switch (t) {
            .TYPE_SINT32, .TYPE_SFIXED32, .TYPE_INT32 => "i32",
            .TYPE_UINT32, .TYPE_FIXED32 => "u32",
            .TYPE_INT64, .TYPE_SINT64, .TYPE_SFIXED64 => "i64",
            .TYPE_UINT64, .TYPE_FIXED64 => "u64",
            .TYPE_BOOL => "bool",
            .TYPE_DOUBLE => "f64",
            .TYPE_FLOAT => "f32",
            .TYPE_STRING, .TYPE_BYTES => "[]const u8",
            .TYPE_ENUM, .TYPE_MESSAGE, .TYPE_GROUP => try self.fieldTypeFqn(allocator, fqn, file, field),
        };

        return try std.mem.concat(allocator, u8, &.{ prefix, infix, postfix });
    }

    fn getFieldDefault(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        field: descriptor.FieldDescriptorProto,
        features: Features,
        nullable: bool,
    ) !?[]const u8 {
        // All repeated fields, across proto2/proto3/editions, have a default
        // of empty. Repeated fields cannot be marked required (or optional)
        // in proto2.
        if (isRepeated(field)) return ".empty";

        // Fields with explicit presence are not set by default. Their custom
        // default value, if any, is exposed in `defaults` instead.
        if (nullable) return "null";

        // Implicit presence fields cannot declare default values; the zero
        // value of their type is used instead.
        if (features.field_presence == .IMPLICIT) {
            return switch (field.type.?) {
                .TYPE_SINT32,
                .TYPE_SFIXED32,
                .TYPE_INT32,
                .TYPE_UINT32,
                .TYPE_FIXED32,
                .TYPE_INT64,
                .TYPE_SINT64,
                .TYPE_SFIXED64,
                .TYPE_UINT64,
                .TYPE_FIXED64,
                .TYPE_FLOAT,
                .TYPE_DOUBLE,
                => "0",
                .TYPE_BOOL => "false",
                .TYPE_STRING, .TYPE_BYTES => "&.{}",
                // The first enumerator, which is zero for open enums. Closed
                // enums (possible as map values) may start at any number.
                .TYPE_ENUM => b: {
                    const e = self.enums.get(field.type_name.?) orelse break :b "@fromBackingInt(0)";
                    const first = if (e.value.items.len > 0) e.value.items[0].number orelse 0 else 0;
                    if (first == 0) break :b "@fromBackingInt(0)";
                    break :b try std.fmt.allocPrint(allocator, "@fromBackingInt({})", .{first});
                },
                else => null,
            };
        }

        // Required fields have no default unless one is declared, forcing
        // them to be initialized.
        return try formatDefaultValue(allocator, field);
    }

    /// Formats the custom `[default = ...]` value of a field as Zig source.
    fn formatDefaultValue(allocator: std.mem.Allocator, field: descriptor.FieldDescriptorProto) !?[]const u8 {
        const default = field.default_value orelse return null;
        return switch (field.type.?) {
            .TYPE_SINT32,
            .TYPE_SFIXED32,
            .TYPE_INT32,
            .TYPE_UINT32,
            .TYPE_FIXED32,
            .TYPE_INT64,
            .TYPE_SINT64,
            .TYPE_SFIXED64,
            .TYPE_UINT64,
            .TYPE_FIXED64,
            .TYPE_BOOL,
            => default,
            .TYPE_FLOAT => if (std.mem.eql(u8, default, "inf"))
                "std.math.inf(f32)"
            else if (std.mem.eql(u8, default, "-inf"))
                "-std.math.inf(f32)"
            else if (std.mem.eql(u8, default, "nan"))
                "std.math.nan(f32)"
            else
                default,
            .TYPE_DOUBLE => if (std.mem.eql(u8, default, "inf"))
                "std.math.inf(f64)"
            else if (std.mem.eql(u8, default, "-inf"))
                "-std.math.inf(f64)"
            else if (std.mem.eql(u8, default, "nan"))
                "std.math.nan(f64)"
            else
                default,
            .TYPE_STRING, .TYPE_BYTES => if (default.len == 0)
                "&.{}"
            else
                try formatSliceEscapeImpl(allocator, default),
            .TYPE_ENUM => try std.mem.concat(allocator, u8, &.{ ".", default }),
            else => null,
        };
    }

    fn getFieldTypeDescriptor(
        _: *GenerationContext,
        allocator: std.mem.Allocator,
        field: descriptor.FieldDescriptorProto,
        features: Features,
    ) ![]const u8 {
        var prefix: []const u8 = "";

        var postfix: []const u8 = "";

        if (isRepeated(field)) {
            if (isPacked(field, features)) {
                prefix = ".{ .packed_repeated = ";
            } else {
                prefix = ".{ .repeated = ";
            }
            postfix = "}";
        }

        const infix: []const u8 = switch (field.type.?) {
            .TYPE_FLOAT => ".{ .scalar = .float }",
            .TYPE_DOUBLE => ".{ .scalar = .double }",
            .TYPE_FIXED32 => ".{ .scalar = .fixed32 }",
            .TYPE_SFIXED32 => ".{ .scalar = .sfixed32 }",
            .TYPE_FIXED64 => ".{ .scalar = .fixed64 }",
            .TYPE_SFIXED64 => ".{ .scalar = .sfixed64 }",
            .TYPE_ENUM => ".@\"enum\"",
            .TYPE_UINT32 => ".{ .scalar = .uint32 }",
            .TYPE_UINT64 => ".{ .scalar = .uint64 }",
            .TYPE_BOOL => ".{ .scalar = .bool }",
            .TYPE_INT32 => ".{ .scalar = .int32 }",
            .TYPE_INT64 => ".{ .scalar = .int64 }",
            .TYPE_SINT32 => ".{ .scalar = .sint32 }",
            .TYPE_SINT64 => ".{ .scalar = .sint64}",
            .TYPE_STRING => ".{ .scalar = .string }",
            .TYPE_BYTES => ".{ .scalar = .bytes }",
            .TYPE_MESSAGE, .TYPE_GROUP => ".submessage",
        };

        return try std.mem.concat(allocator, u8, &.{ prefix, infix, postfix });
    }

    /// Formats the runtime features of a field that differ from the defaults
    /// of `protobuf.Features`, as a struct literal. Null if none differ.
    fn getFieldFeatures(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        message: descriptor.DescriptorProto,
        field: descriptor.FieldDescriptorProto,
        features: Features,
    ) !?[]const u8 {
        var parts: std.ArrayList([]const u8) = .empty;
        if (self.isDelimited(message, field, features)) {
            try parts.append(allocator, ".message_encoding = .delimited");
        }
        if (field.type == .TYPE_STRING and features.utf8_validation == .VERIFY) {
            try parts.append(allocator, ".utf8_validation = .verify");
        }
        if (!isRepeated(field) and features.field_presence == .LEGACY_REQUIRED) {
            try parts.append(allocator, ".legacy_required = true");
        }
        if (parts.items.len == 0) return null;

        const joined = try std.mem.join(allocator, ", ", parts.items);
        return try std.fmt.allocPrint(allocator, ".{{ {s} }}", .{joined});
    }

    /// Adds the converter of `options` to the `json_options` of the generated
    /// file of `package`. Reports a key that two fields of the package give
    /// two different modules, from two options files.
    fn useJsonConverter(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        package: []const u8,
        field_fqn: []const u8,
        options: *const FileFieldOptions,
    ) !void {
        const key = options.json_override orelse return;
        const module = options.json_converter_module.?;
        const entry = try self.package_json_converters.getOrPut(package);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        for (entry.value_ptr.items) |c| {
            if (!std.mem.eql(u8, c.key, key)) continue;
            if (!std.mem.eql(u8, c.module, module) and self.res.@"error" == null) {
                self.res.@"error" = try std.fmt.allocPrint(
                    allocator,
                    "options file {s}: {s} has json_override={s}, the module {s}, but other fields of package {s} use the key {s} for the module {s}: use another key",
                    .{ options.path, field_fqn, key, module, package, key, c.module },
                );
            }
            return;
        }
        try entry.value_ptr.append(allocator, .{ .key = key, .module = module });
    }

    /// Whether a field of `message` has a `json_override` in an options file.
    fn hasJsonOverride(self: *GenerationContext, allocator: std.mem.Allocator, message_fqn: FullName, message: descriptor.DescriptorProto) !bool {
        for (message.field.items) |f| {
            const field_fqn = try message_fqn.append(allocator, f.name.?);
            if (self.file_field_options.get(field_fqn.buf)) |o| if (o.json_override != null) return true;
        }
        return false;
    }

    fn generateFieldDescriptor(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        message_fqn: FullName,
        message: descriptor.DescriptorProto,
        field: descriptor.FieldDescriptorProto,
        features: Features,
    ) !void {
        const name = try escapeName(allocator, field.name.?);
        const descStr = try self.getFieldTypeDescriptor(allocator, field, features);
        const field_fqn = try message_fqn.append(allocator, field.name.?);
        const file_options: ?*FileFieldOptions = self.file_field_options.getPtr(field_fqn.buf);
        if (file_options) |o| {
            o.used = true;
            // protobuf.json reads the options of the fields of the message,
            // not of the members of its oneofs (proto3 `optional` fields are
            // fields of the message).
            if (field.oneof_index != null and self.amountOfElementsInOneofUnion(message, field.oneof_index) > 1) {
                if (self.res.@"error" == null) self.res.@"error" = try std.fmt.allocPrint(
                    allocator,
                    "options file {s}: {s} is a member of a oneof, which cannot have json_override yet",
                    .{ o.path, field_fqn.buf },
                );
            }
            try self.useJsonConverter(allocator, file.package.?, field_fqn.buf, o);
        }
        const line = if (file_options) |o| line: {
            const featuresStr = try self.getFieldFeatures(allocator, message, field, features) orelse ".{}";
            // `json_override` is checked to be an identifier when read.
            break :line try std.fmt.allocPrint(
                allocator,
                "        .{s} = fdo({?d}, {s}, {s}, .{{ .json_override = \"{s}\" }}),\n",
                .{ name, field.number, descStr, featuresStr, o.json_override.? },
            );
        } else if (try self.getFieldFeatures(allocator, message, field, features)) |featuresStr|
            try std.fmt.allocPrint(allocator, "        .{s} = fdf({?d}, {s}, {s}),\n", .{ name, field.number, descStr, featuresStr })
        else
            try std.fmt.allocPrint(allocator, "        .{s} = fd({?d}, {s}),\n", .{ name, field.number, descStr });
        try lines.append(allocator, line);
    }

    fn generateFieldDeclaration(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        field: descriptor.FieldDescriptorProto,
        features: Features,
    ) !void {
        const type_str = try self.getFieldType(allocator, fqn, file, field, features, .field);
        const field_name = try escapeName(allocator, field.name.?);
        const nullable = type_str[0] == '?';

        if (try self.getFieldDefault(allocator, field, features, nullable)) |default_value| {
            try lines.append(
                allocator,
                try std.fmt.allocPrint(allocator, "    {s}: {s} = {s},\n", .{ field_name, type_str, default_value }),
            );
        } else {
            try lines.append(
                allocator,
                try std.fmt.allocPrint(allocator, "    {s}: {s},\n", .{ field_name, type_str }),
            );
        }
    }

    /// this function returns the amount of options available for a given "oneof" declaration
    ///
    /// since protobuf 3.14, optional values in proto3 are wrapped in a single-element
    /// oneof to enable optional behavior in most languages. since we have optional types
    /// in zig, we can not use it for a better end-user experience and for readability
    fn amountOfElementsInOneofUnion(_: *GenerationContext, message: descriptor.DescriptorProto, oneof_index: ?i32) u32 {
        if (oneof_index == null) return 0;

        var count: u32 = 0;
        for (message.field.items) |f| {
            if (oneof_index == f.oneof_index)
                count += 1;
        }

        return count;
    }

    fn generateMessages(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        /// Message declaring `messages`, null for top-level messages.
        parent: ?descriptor.DescriptorProto,
        messages: std.ArrayList(descriptor.DescriptorProto),
        root_path: []const i32,
        message_field_number: i32,
        /// Resolved features of the scope declaring `messages`.
        scope_features: Features,
    ) !void {
        for (messages.items, 0..) |message, message_i| {
            const m: descriptor.DescriptorProto = message;
            const messageFqn = try fqn.append(allocator, m.name.?);

            // WKT messages are re-exported from protobuf.wkt instead of being inlined.
            if (isWktMessage(messageFqn)) {
                // Only emit a top-level re-export (not for nested types, which live inside the WKT).
                var is_top_level_wkt = false;
                for (wkt_message_fqns) |wkt_fqn| {
                    if (std.mem.eql(u8, messageFqn.buf, wkt_fqn)) {
                        is_top_level_wkt = true;
                        break;
                    }
                }
                if (is_top_level_wkt) {
                    try lines.append(allocator, "\n");
                    try lines.append(
                        allocator,
                        try std.fmt.allocPrint(allocator, "pub const {s} = protobuf.wkt.{s};\n", .{ m.name.?, m.name.? }),
                    );
                }
                continue;
            }

            // Map entries are synthesized from their map field, and inherit
            // the features of that field rather than those of the scope.
            var message_features = scope_features.merge(if (m.options) |o| o.features else null);
            if (isMapEntry(m)) if (parent) |p| for (p.field.items) |pf| {
                const type_name = pf.type_name orelse continue;
                if (std.mem.eql(u8, type_name[1..], messageFqn.buf)) {
                    message_features = scope_features.forField(file, p, pf);
                }
            };

            if (self.reservedMember(m)) |reserved| {
                try self.reportMemberClash(allocator, messageFqn, reserved);
                continue;
            }

            // Build the path for this message: root_path + [message_field_number, message_i]
            var message_path: std.ArrayList(i32) = .empty;
            defer message_path.deinit(allocator);
            try message_path.appendSlice(allocator, root_path);
            try message_path.append(allocator, message_field_number);
            try message_path.append(allocator, @intCast(message_i));

            try lines.append(allocator, "\n");

            // Add leading comment if available
            if (SourceCodeInfo.getRepeatedFieldLocation(
                file,
                root_path,
                message_field_number,
                message_i,
            )) |loc| {
                if (loc.leading_comments) |leading_comments| {
                    try SourceCodeInfo.appendComment(allocator, lines, leading_comments);
                }
            }

            try lines.append(
                allocator,
                try std.fmt.allocPrint(allocator, "pub const {f} = struct {{\n", .{std.zig.fmtId(m.name.?)}),
            );

            // Oneof declarations of nested messages are referenced through
            // the message path, as an enclosing message may declare a oneof
            // with the same name, which Zig would report as ambiguous.
            const union_scope: []const u8 = if (parent == null) "" else try std.mem.concat(
                allocator,
                u8,
                &.{ try escapePath(allocator, messageFqn.buf[file.package.?.len + 1 ..]), "." },
            );

            // append all fields that are not part of a oneof
            for (m.field.items) |f| {
                if (f.oneof_index == null or self.amountOfElementsInOneofUnion(m, f.oneof_index) == 1) {
                    try self.generateFieldDeclaration(allocator, lines, messageFqn, file, f, message_features.forField(file, m, f));
                }
            }

            // print all oneof fields
            for (m.oneof_decl.items, 0..) |oneof, i| {
                const union_element_count = self.amountOfElementsInOneofUnion(m, @as(i32, @intCast(i)));
                if (union_element_count > 1) {
                    const oneof_name = oneof.name.?;
                    try lines.append(allocator, try std.fmt.allocPrint(
                        allocator,
                        // Oneof fields across proto2, proto3, and editions
                        // are "not set" by default, which is represented as
                        // the null value here.
                        "    {s}: ?{s}{s}_union = null,\n",
                        .{ try escapeName(allocator, oneof_name), union_scope, oneof_name },
                    ));
                }
            }
            if (m.extension_range.items.len > 0) {
                for ([_][]const u8{ "_extensions", "_extensions_info" }) |name| {
                    if (self.definesMember(m, name)) try self.reportMemberClash(allocator, messageFqn, name);
                }
                // Wire records of the extensions, see `protobuf.Extension`.
                try lines.append(allocator, "    _extensions: protobuf.ExtensionSet = .empty,\n");
            }
            if (self.shouldPreserveUnknownFields(m)) {
                if (self.definesMember(m, "_unknown_fields")) try self.reportMemberClash(allocator, messageFqn, "_unknown_fields");
                try lines.append(allocator, "    _unknown_fields: []const u8 = &.{},\n");
            }

            // then print the oneof declarations
            for (m.oneof_decl.items, 0..) |oneof, i| {
                // only emit unions that have more than one element
                const union_element_count = self.amountOfElementsInOneofUnion(m, @as(i32, @intCast(i)));
                if (union_element_count > 1) {
                    const oneof_name = oneof.name.?;

                    for ([_][]const u8{
                        try std.fmt.allocPrint(allocator, "{s}_union", .{oneof_name}),
                        try std.fmt.allocPrint(allocator, "_{s}_case", .{oneof_name}),
                    }) |name| {
                        if (self.definesMember(m, name)) try self.reportMemberClash(allocator, messageFqn, name);
                    }

                    try lines.append(allocator, try std.fmt.allocPrint(allocator,
                        \\
                        \\    pub const _{s}_case = enum {{
                        \\
                    , .{oneof_name}));

                    for (m.field.items) |field| {
                        const f: descriptor.FieldDescriptorProto = field;
                        if (f.oneof_index orelse -1 == @as(i32, @intCast(i))) {
                            const name = try escapeName(allocator, f.name.?);
                            try lines.append(allocator, try std.fmt.allocPrint(allocator, "      {s},\n", .{name}));
                        }
                    }

                    try lines.append(allocator, try std.fmt.allocPrint(allocator,
                        \\    }};
                        \\    pub const {s}_union = union({s}_{s}_case) {{
                        \\
                    , .{ oneof_name, union_scope, oneof_name }));

                    for (m.field.items) |field| {
                        const f: descriptor.FieldDescriptorProto = field;
                        if (f.oneof_index orelse -1 == @as(i32, @intCast(i))) {
                            const name = try escapeName(allocator, f.name.?);
                            const typeStr = try self.getFieldType(allocator, messageFqn, file, f, message_features.forField(file, m, f), .oneof_member);
                            try lines.append(allocator, try std.fmt.allocPrint(
                                allocator,
                                "      {s}: {s},\n",
                                .{ name, typeStr },
                            ));
                        }
                    }

                    try lines.append(allocator,
                        \\    pub const _desc_table  = .{
                        \\
                    );

                    for (m.field.items) |field| {
                        const f: descriptor.FieldDescriptorProto = field;
                        if (f.oneof_index orelse -1 == @as(i32, @intCast(i))) {
                            try self.generateFieldDescriptor(allocator, lines, file, messageFqn, m, f, message_features.forField(file, m, f));
                        }
                    }

                    try lines.append(allocator,
                        \\      };
                        \\    };
                        \\
                    );
                }
            }

            // Marks the entries of map fields, which JSON encodes as objects.
            if (isMapEntry(m)) try lines.append(allocator,
                \\
                \\    /// This message is the entry of a map field.
                \\    pub const _map_entry = true;
                \\
            );

            // field descriptors
            try lines.append(allocator,
                \\
                \\    pub const _desc_table = .{
                \\
            );

            // first print fields
            for (m.field.items) |f| {
                if (f.oneof_index == null or self.amountOfElementsInOneofUnion(m, f.oneof_index) == 1) {
                    try self.generateFieldDescriptor(allocator, lines, file, messageFqn, m, f, message_features.forField(file, m, f));
                }
            }

            // print all oneof fields
            for (m.oneof_decl.items, 0..) |oneof, i| {
                // only emit unions that have more than one element
                const union_element_count = self.amountOfElementsInOneofUnion(m, @as(i32, @intCast(i)));
                if (union_element_count > 1) {
                    const oneof_name = oneof.name.?;
                    try lines.append(
                        allocator,
                        try std.fmt.allocPrint(
                            allocator,
                            "    .{s} = fd(null, .{{ .oneof  = {s}{s}_union }}),\n",
                            .{ try escapeName(allocator, oneof_name), union_scope, oneof_name },
                        ),
                    );
                }
            }

            try lines.append(allocator,
                \\    };
                \\
            );

            // protobuf.json writes a nested message with the converters of
            // its own file, read from this declaration.
            if (try self.hasJsonOverride(allocator, messageFqn, m)) {
                if (self.definesMember(m, "_json_options")) try self.reportMemberClash(allocator, messageFqn, "_json_options");
                try lines.append(allocator,
                    \\
                    \\    /// The JSON converters of the fields of this message, which
                    \\    /// `protobuf.json` uses when the message is nested in another.
                    \\    pub const _json_options = json_options;
                    \\
                );
            }
            try self.generateDefaults(allocator, lines, messageFqn, file, m, message_features);
            try self.generateExtensionsInfo(allocator, lines, file, m);
            try self.generateMessageOptions(allocator, lines, file, messageFqn, m);

            // For nested enums, root_path is the message's path and field number is 4 (enum_type in DescriptorProto)
            try self.generateEnums(allocator, lines, messageFqn, file, m.enum_type, message_path.items, 4, message_features);
            // For nested messages, root_path is the message's path and field number is 3 (nested_type in DescriptorProto)
            try self.generateMessages(allocator, lines, messageFqn, file, m, m.nested_type, message_path.items, 3, message_features);
            try self.generateExtensions(allocator, lines, messageFqn, file, m.extension, message_features);

            try lines.append(allocator, try std.fmt.allocPrint(allocator,
                \\
                \\    /// Encodes the message to the writer
                \\    /// The allocator is used to generate submessages internally.
                \\    /// Hence, an ArenaAllocator is a preferred choice if allocations are a bottleneck.
                \\    pub fn encode(
                \\        self: @This(),
                \\        writer: *std.Io.Writer,
                \\        allocator: std.mem.Allocator,
                \\    ) (std.Io.Writer.Error || std.mem.Allocator.Error)!void {{
                \\        return protobuf.encode(writer, allocator, self);
                \\    }}
                \\
                \\    /// Decodes the message from the bytes read from the reader.
                \\    pub fn decode(
                \\        reader: *std.Io.Reader,
                \\        allocator: std.mem.Allocator,
                \\    ) (protobuf.DecodingError || std.Io.Reader.Error || std.mem.Allocator.Error)!@This() {{
                \\        return protobuf.decode(@This(), reader, allocator);
                \\    }}
                \\
                \\    /// Streaming pull-decoder: walks a `std.Io.Reader` one wire
                \\    /// field at a time without allocating. See `src/stream.zig`.
                \\    pub const StreamDecoder = protobuf.StreamDecoder(@This());
                \\
                \\    /// Deinitializes and frees the memory associated with the message.
                \\    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {{
                \\        return protobuf.deinit(allocator, self);
                \\    }}
                \\
                \\    /// Duplicates the message.
                \\    pub fn dupe(self: @This(), allocator: std.mem.Allocator) std.mem.Allocator.Error!@This() {{
                \\        return protobuf.dupe(@This(), self, allocator);
                \\    }}
                \\
                \\    /// Decodes the message from the JSON string.
                \\    pub fn jsonDecode(
                \\        input: []const u8,
                \\        options: std.json.ParseOptions,
                \\        allocator: std.mem.Allocator,
                \\    ) !std.json.Parsed(@This()) {{
                \\        return protobuf.json.decode(@This(), input, options, allocator);
                \\    }}
                \\  
                \\    /// Encodes the message to a JSON string.
                \\    pub fn jsonEncode(
                \\        self: @This(),
                \\        options: std.json.Stringify.Options,
                \\        pb_options: protobuf.json.Options,
                \\        allocator: std.mem.Allocator,
                \\    ) ![]const u8 {{
                \\        return protobuf.json.encode(self, options, pb_options, allocator, json_options);
                \\    }}
                \\
                \\    /// This method is used by std.json
                \\    /// internally for deserialization. DO NOT RENAME!
                \\    pub fn jsonParse(
                \\        allocator: std.mem.Allocator,
                \\        source: anytype,
                \\        options: std.json.ParseOptions,
                \\    ) !@This() {{
                \\        return protobuf.json.parse(@This(), allocator, source, options, json_options);
                \\    }}
                \\
                \\}};
                \\
            , .{}));
        }
    }

    /// Whether the option values of `file` are emitted. protoc only strips the
    /// source-retention options of the files to generate; the other files of
    /// the request (their dependencies) keep them, so they get no options.
    fn emitsOptions(self: *GenerationContext, file: descriptor.FileDescriptorProto) bool {
        for (self.req.file_to_generate.items) |name| {
            if (std.mem.eql(u8, name, file.name.?)) return true;
        }
        return false;
    }

    /// Returns `options`, a `google.protobuf.*Options` message, as a Zig
    /// literal: an anonymous struct of its set fields, where custom options
    /// are keyed by their full name. Returns null when there are no options to
    /// emit.
    fn encodeOptions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        file: descriptor.FileDescriptorProto,
        options: anytype,
    ) !?[]const u8 {
        if (!self.emitsOptions(file)) return null;
        const o = options orelse return null;

        // The encoded options, for the usual decoding APIs.
        var raw: std.Io.Writer.Allocating = .init(allocator);
        try o.encode(&raw.writer, allocator);
        if (raw.written().len == 0) return null;

        var w: std.Io.Writer.Allocating = .init(allocator);
        try self.writeStructLiteral(allocator, &w.writer, o);
        const fields = w.written()[".{".len .. w.written().len - "}".len];
        return try std.fmt.allocPrint(allocator, ".{{ .@\"#raw\" = {s},{s}}}", .{
            try formatSliceEscapeImpl(allocator, raw.written()),
            fields,
        });
    }

    /// Fully qualified name (with a leading dot) of a message type of the
    /// bootstrapped `google.protobuf` bindings.
    fn descriptorFqn(comptime T: type) []const u8 {
        const type_name = @typeName(T);
        const index = comptime std.mem.lastIndexOf(u8, type_name, ".pb.").?;
        return ".google.protobuf." ++ type_name[index + ".pb.".len ..];
    }

    /// Writes a decoded message of the bootstrapped `google.protobuf`
    /// bindings as a literal, including its custom options (extensions).
    fn writeStructLiteral(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        w: *std.Io.Writer,
        message: anytype,
    ) !void {
        const T = @TypeOf(message);
        try w.writeAll(".{");
        var empty = true;
        const struct_info = @typeInfo(T).@"struct";
        inline for (struct_info.field_names, struct_info.field_types) |field_name, Field| {
            if (comptime !@hasField(@TypeOf(T._desc_table), field_name)) continue;
            const value = @field(message, field_name);
            const present = switch (@typeInfo(Field)) {
                .optional => value != null,
                .@"struct" => if (comptime @hasField(Field, "items")) value.items.len > 0 else true,
                else => true,
            };
            if (present) {
                try w.print(" .{f} = ", .{std.zig.fmtId(field_name)});
                try self.writeValueLiteral(allocator, w, if (comptime @typeInfo(Field) == .optional) value.? else value);
                try w.writeByte(',');
                empty = false;
            }
        }
        if (comptime @hasField(T, "_extensions")) {
            if (try self.writeExtensionFields(allocator, w, descriptorFqn(T), message._extensions.bytes())) empty = false;
        }
        try w.writeAll(if (empty) "}" else " }");
    }

    /// Writes a value of the bootstrapped `google.protobuf` bindings.
    fn writeValueLiteral(self: *GenerationContext, allocator: std.mem.Allocator, w: *std.Io.Writer, value: anytype) !void {
        const T = @TypeOf(value);
        switch (@typeInfo(T)) {
            .bool, .int => try w.print("{}", .{value}),
            .float => try writeFloatLiteral(w, value),
            .@"enum" => try writeEnumLiteral(w, T, @backingInt(value)),
            .pointer => try w.writeAll(try formatSliceEscapeImpl(allocator, value)),
            .@"struct" => if (comptime @hasField(T, "items")) {
                try w.writeAll(".{");
                for (value.items, 0..) |item, i| {
                    try w.writeAll(if (i == 0) " " else ", ");
                    try self.writeValueLiteral(allocator, w, item);
                }
                try w.writeAll(" }");
            } else try self.writeStructLiteral(allocator, w, value),
            else => @compileError("unsupported option type " ++ @typeName(T)),
        }
    }

    fn writeFloatLiteral(w: *std.Io.Writer, value: anytype) !void {
        const F = @TypeOf(value);
        if (std.math.isNan(value)) return w.print("std.math.nan({s})", .{@typeName(F)});
        if (std.math.isInf(value)) return w.print("{s}std.math.inf({s})", .{ if (value < 0) "-" else "", @typeName(F) });
        // Scientific notation is always a float literal, even for integers.
        try w.print("{e}", .{value});
    }

    fn writeEnumLiteral(w: *std.Io.Writer, comptime E: type, number: i32) !void {
        const enum_info = @typeInfo(E).@"enum";
        inline for (enum_info.field_names, enum_info.field_values) |field_name, field_value| {
            if (field_value == number) return w.print(".{f}", .{std.zig.fmtId(field_name)});
        }
        try w.print("{}", .{number});
    }

    /// A field of wire data, and its value bytes (after the tag).
    const WireField = struct { tag: pb.wire.Tag, value: []const u8 };

    /// Splits wire data into its fields, stopping at an EGROUP tag.
    fn splitWireFields(allocator: std.mem.Allocator, bytes: []const u8) !std.ArrayList(WireField) {
        var fields: std.ArrayList(WireField) = .empty;
        var reader: std.Io.Reader = .fixed(bytes);
        while (reader.seek < reader.end) {
            const tag, _ = try pb.wire.Tag.decode(&reader);
            if (tag.wire_type == .egroup) break;
            const start = reader.seek;
            _ = try pb.wire.skipField(&reader, tag);
            try fields.append(allocator, .{ .tag = tag, .value = bytes[start..reader.seek] });
        }
        return fields;
    }

    /// Writes the extension fields of `records` (wire data of a message of
    /// type `extendee`) as ` .@"full.name" = value,` entries. Fields of
    /// extensions missing from the request are kept as raw bytes, keyed by
    /// their field number. Returns whether anything was written.
    fn writeExtensionFields(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        w: *std.Io.Writer,
        extendee: []const u8,
        records: []const u8,
    ) !bool {
        if (records.len == 0) return false;
        const fields = try splitWireFields(allocator, records);
        var written = false;
        for (fields.items, 0..) |field, i| {
            // Each field number is written once, from all of its occurrences.
            if (seenBefore(fields.items[0..i], field.tag.field)) continue;
            const key = try std.fmt.allocPrint(allocator, "{s}#{d}", .{ extendee, field.tag.field });
            if (self.extensions.get(key)) |ext| {
                try w.print(" .{f} = ", .{std.zig.fmtId(ext.full_name)});
                try self.writeFieldValue(allocator, w, ext.field, fields.items);
            } else {
                try w.print(" .@\"{d}\" = ", .{field.tag.field});
                try w.writeAll(try formatSliceEscapeImpl(allocator, try concatFieldValues(allocator, fields.items, field.tag.field)));
            }
            try w.writeByte(',');
            written = true;
        }
        return written;
    }

    fn seenBefore(fields: []const WireField, number: u29) bool {
        for (fields) |f| if (f.tag.field == number) return true;
        return false;
    }

    fn concatFieldValues(allocator: std.mem.Allocator, fields: []const WireField, number: u29) ![]const u8 {
        var result: std.ArrayList(u8) = .empty;
        for (fields) |f| if (f.tag.field == number) try result.appendSlice(allocator, f.value);
        return result.items;
    }

    /// Writes the value of `field` from its occurrences in `fields`.
    fn writeFieldValue(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        w: *std.Io.Writer,
        field: descriptor.FieldDescriptorProto,
        fields: []const WireField,
    ) !void {
        const number: u29 = @intCast(field.number.?);
        const t = field.type.?;
        if (t == .TYPE_MESSAGE or t == .TYPE_GROUP) {
            if (isRepeated(field)) {
                try w.writeAll(".{");
                var first = true;
                for (fields) |f| if (f.tag.field == number) {
                    try w.writeAll(if (first) " " else ", ");
                    try self.writeDescribedMessage(allocator, w, field.type_name.?, try messagePayload(f));
                    first = false;
                };
                return w.writeAll(" }");
            }
            // Occurrences of a singular message are merged.
            return self.writeDescribedMessage(allocator, w, field.type_name.?, try self.mergeMessages(allocator, fields, number, t == .TYPE_GROUP));
        }

        // Scalars: a repeated field lists every element, packed or not; a
        // singular field keeps its last value.
        var elements: std.ArrayList([]const u8) = .empty;
        for (fields) |f| if (f.tag.field == number) {
            var reader: std.Io.Reader = .fixed(f.value);
            if (f.tag.wire_type == .len and t != .TYPE_STRING and t != .TYPE_BYTES) {
                const len, _ = try pb.wire.decodeScalar(.int32, &reader);
                _ = len;
                while (reader.seek < reader.end) {
                    try elements.append(allocator, try self.scalarLiteral(allocator, field, &reader, .varint));
                }
            } else {
                try elements.append(allocator, try self.scalarLiteral(allocator, field, &reader, f.tag.wire_type));
            }
        };
        if (!isRepeated(field)) return w.writeAll(elements.items[elements.items.len - 1]);
        try w.writeAll(".{");
        for (elements.items, 0..) |e, i| try w.print("{s}{s}", .{ if (i == 0) " " else ", ", e });
        try w.writeAll(" }");
    }

    /// The fields of a message value: after the length prefix of a
    /// length-delimited message; a group ends at its EGROUP tag, where
    /// `splitWireFields` stops.
    fn messagePayload(f: WireField) ![]const u8 {
        if (f.tag.wire_type != .len) return f.value;
        var reader: std.Io.Reader = .fixed(f.value);
        _, _ = try pb.wire.decodeScalar(.int32, &reader);
        return f.value[reader.seek..];
    }

    /// Concatenates the payloads of the occurrences of a message field, which
    /// decodes as their merge.
    fn mergeMessages(self: *GenerationContext, allocator: std.mem.Allocator, fields: []const WireField, number: u29, group: bool) ![]const u8 {
        _ = self;
        var result: std.ArrayList(u8) = .empty;
        for (fields) |f| if (f.tag.field == number) {
            if (group) {
                // Drop the EGROUP tag ending each occurrence.
                for ((try splitWireFields(allocator, f.value)).items) |inner| {
                    var tag_buf: [10]u8 = undefined;
                    var tag_w: std.Io.Writer = .fixed(&tag_buf);
                    try writeRawVarint(&tag_w, @as(u32, @bitCast(inner.tag)));
                    try result.appendSlice(allocator, tag_w.buffered());
                    try result.appendSlice(allocator, inner.value);
                }
            } else {
                var reader: std.Io.Reader = .fixed(f.value);
                _, _ = try pb.wire.decodeScalar(.int32, &reader);
                try result.appendSlice(allocator, f.value[reader.seek..]);
            }
        };
        return result.items;
    }

    /// Returns the literal of a scalar value of `field`, read from `reader`.
    /// For packed values, `wire_type` is the one of each element.
    fn scalarLiteral(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        field: descriptor.FieldDescriptorProto,
        reader: *std.Io.Reader,
        wire_type: pb.wire.Type,
    ) ![]const u8 {
        _ = wire_type;
        return switch (field.type.?) {
            .TYPE_STRING, .TYPE_BYTES => b: {
                const len, _ = try pb.wire.decodeScalar(.int32, reader);
                break :b try formatSliceEscapeImpl(allocator, try reader.take(@intCast(len)));
            },
            .TYPE_BOOL => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.bool, reader))[0]}),
            .TYPE_INT32 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.int32, reader))[0]}),
            .TYPE_INT64 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.int64, reader))[0]}),
            .TYPE_UINT32 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.uint32, reader))[0]}),
            .TYPE_UINT64 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.uint64, reader))[0]}),
            .TYPE_SINT32 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.sint32, reader))[0]}),
            .TYPE_SINT64 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.sint64, reader))[0]}),
            .TYPE_FIXED32 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.fixed32, reader))[0]}),
            .TYPE_FIXED64 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.fixed64, reader))[0]}),
            .TYPE_SFIXED32 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.sfixed32, reader))[0]}),
            .TYPE_SFIXED64 => try std.fmt.allocPrint(allocator, "{}", .{(try pb.wire.decodeScalar(.sfixed64, reader))[0]}),
            .TYPE_FLOAT, .TYPE_DOUBLE => b: {
                var w: std.Io.Writer.Allocating = .init(allocator);
                if (field.type.? == .TYPE_FLOAT) {
                    try writeFloatLiteral(&w.writer, (try pb.wire.decodeScalar(.float, reader))[0]);
                } else {
                    try writeFloatLiteral(&w.writer, (try pb.wire.decodeScalar(.double, reader))[0]);
                }
                break :b w.written();
            },
            .TYPE_ENUM => b: {
                const number = (try pb.wire.decodeScalar(.int32, reader))[0];
                if (self.enums.get(field.type_name.?)) |e| for (e.value.items) |v| {
                    if (v.number == number) break :b try std.fmt.allocPrint(allocator, ".{f}", .{std.zig.fmtId(v.name.?)});
                };
                break :b try std.fmt.allocPrint(allocator, "{}", .{number});
            },
            .TYPE_MESSAGE, .TYPE_GROUP => unreachable,
        };
    }

    /// Writes wire data of the message type `type_name` of the request as a
    /// literal, using its descriptor. Fields matching no field or extension
    /// are kept as raw bytes, keyed by their field number.
    fn writeDescribedMessage(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        w: *std.Io.Writer,
        type_name: []const u8,
        bytes: []const u8,
    ) anyerror!void {
        const message = self.messages.get(type_name) orelse {
            return w.writeAll(try formatSliceEscapeImpl(allocator, bytes));
        };
        const fields = try splitWireFields(allocator, bytes);
        try w.writeAll(".{");
        var empty = true;
        for (message.field.items) |field| {
            if (!seenBefore(fields.items, @intCast(field.number.?))) continue;
            try w.print(" .{f} = ", .{std.zig.fmtId(field.name.?)});
            try self.writeFieldValue(allocator, w, field, fields.items);
            try w.writeByte(',');
            empty = false;
        }
        // Extensions of the message, and fields unknown to its descriptor.
        const message_set = if (message.options) |o| o.message_set_wire_format orelse false else false;
        var others: std.ArrayList(u8) = .empty;
        for (fields.items) |f| {
            if (hasFieldNumber(message, f.tag.field)) continue;
            if (message_set and f.tag.field == 1 and f.tag.wire_type == .sgroup) {
                // A MessageSet item: the extension `type_id`, holding `message`.
                try appendMessageSetItem(allocator, &others, f.value);
                continue;
            }
            var tag_buf: [10]u8 = undefined;
            var tag_w: std.Io.Writer = .fixed(&tag_buf);
            try writeRawVarint(&tag_w, @as(u32, @bitCast(f.tag)));
            try others.appendSlice(allocator, tag_w.buffered());
            try others.appendSlice(allocator, f.value);
        }
        if (try self.writeExtensionFields(allocator, w, type_name, others.items)) empty = false;
        try w.writeAll(if (empty) "}" else " }");
    }

    /// Appends a MessageSet item (the fields of its group) to `records` as the
    /// length-delimited field `type_id` holding `message`.
    fn appendMessageSetItem(allocator: std.mem.Allocator, records: *std.ArrayList(u8), item: []const u8) !void {
        var type_id: ?u64 = null;
        var payload: []const u8 = &.{};
        for ((try splitWireFields(allocator, item)).items) |f| {
            var reader: std.Io.Reader = .fixed(f.value);
            if (f.tag.field == 2 and f.tag.wire_type == .varint) {
                type_id = (try pb.wire.decodeScalar(.uint64, &reader))[0];
            } else if (f.tag.field == 3 and f.tag.wire_type == .len) {
                payload = f.value;
            }
        }
        const id = type_id orelse return;
        var buf: [10]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try writeRawVarint(&w, (id << 3) | @backingInt(pb.wire.Type.len));
        try records.appendSlice(allocator, w.buffered());
        // `payload` is still length-prefixed, as a length-delimited value.
        try records.appendSlice(allocator, if (payload.len > 0) payload else "\x00");
    }

    fn hasFieldNumber(message: descriptor.DescriptorProto, number: u29) bool {
        for (message.field.items) |field| if (field.number == number) return true;
        return false;
    }

    fn writeRawVarint(w: *std.Io.Writer, value: u64) !void {
        var v = value;
        while (v > 0x7F) : (v >>= 7) try w.writeByte(0x80 | @as(u8, @truncate(v)));
        try w.writeByte(@intCast(v));
    }

    /// Emits `pub const <decl> = .{ .<name> = <options>, ... };` for the
    /// elements of `items` that have options. Returns whether it emitted it.
    fn generateOptionsTable(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        comptime decl: []const u8,
        comptime doc: []const u8,
        items: anytype,
    ) !bool {
        var emitted = false;
        for (items) |item| {
            const encoded = try self.encodeOptions(allocator, file, item.options) orelse continue;
            if (!emitted) {
                try lines.append(allocator, "\n    /// " ++ doc ++ "\n    pub const " ++ decl ++ " = .{\n");
                emitted = true;
            }
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "        .{f} = {s},\n",
                .{ std.zig.fmtId(item.name.?), encoded },
            ));
        }
        if (emitted) try lines.append(allocator, "    };\n");
        return emitted;
    }

    /// Emits the options of a message, of its fields and of its oneofs.
    fn generateMessageOptions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        fqn: FullName,
        message: descriptor.DescriptorProto,
    ) !void {
        if (try self.encodeOptions(allocator, file, message.options)) |encoded| {
            if (self.definesMember(message, "_options")) try self.reportMemberClash(allocator, fqn, "_options");
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "\n    /// Options of the message (`google.protobuf.MessageOptions`).\n    pub const _options = {s};\n",
                .{encoded},
            ));
        }
        if (try self.generateOptionsTable(
            allocator,
            lines,
            file,
            "_field_options",
            "Options of the fields that have some (`google.protobuf.FieldOptions`).",
            message.field.items,
        )) {
            if (self.definesMember(message, "_field_options")) try self.reportMemberClash(allocator, fqn, "_field_options");
        }
        if (try self.generateOptionsTable(
            allocator,
            lines,
            file,
            "_oneof_options",
            "Options of the oneofs that have some (`google.protobuf.OneofOptions`).",
            message.oneof_decl.items,
        )) {
            if (self.definesMember(message, "_oneof_options")) try self.reportMemberClash(allocator, fqn, "_oneof_options");
        }
    }

    /// Emits the options of an enum and of its values.
    fn generateEnumOptions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        e: descriptor.EnumDescriptorProto,
    ) !void {
        if (try self.encodeOptions(allocator, file, e.options)) |encoded| {
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "\n    /// Options of the enum (`google.protobuf.EnumOptions`).\n    pub const _options = {s};\n",
                .{encoded},
            ));
        }
        _ = try self.generateOptionsTable(
            allocator,
            lines,
            file,
            "_value_options",
            "Options of the values that have some (`google.protobuf.EnumValueOptions`).",
            e.value.items,
        );
    }

    /// Emits the options of a service and of its methods.
    fn generateServiceOptions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        service: descriptor.ServiceDescriptorProto,
    ) !void {
        if (try self.encodeOptions(allocator, file, service.options)) |encoded| {
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "\n    /// Options of the service (`google.protobuf.ServiceOptions`).\n    pub const _options = {s};\n",
                .{encoded},
            ));
        }
        _ = try self.generateOptionsTable(
            allocator,
            lines,
            file,
            "_method_options",
            "Options of the methods that have some (`google.protobuf.MethodOptions`).",
            service.method.items,
        );
    }

    /// Records the options of `file`, for the `_file_options` declaration of
    /// its package.
    fn recordFileOptions(self: *GenerationContext, allocator: std.mem.Allocator, file: descriptor.FileDescriptorProto) !void {
        const encoded = try self.encodeOptions(allocator, file, file.options) orelse return;
        const entry = try self.package_file_options.getOrPut(file.package.?);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(allocator, try std.fmt.allocPrint(
            allocator,
            "    .{f} = {s},\n",
            .{ std.zig.fmtId(file.name.?), encoded },
        ));
    }

    /// Emits `defaults`, holding the custom `[default = ...]` values of the
    /// fields with explicit presence. Such fields are `null` when unset, in
    /// which case their value is the one declared here.
    fn generateDefaults(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        message: descriptor.DescriptorProto,
        message_features: Features,
    ) !void {
        var emitted = false;
        for (message.field.items) |f| {
            if (isRepeated(f) or f.default_value == null) continue;
            const features = message_features.forField(file, message, f);
            if (!hasExplicitPresence(f, features)) continue;
            const value = try formatDefaultValue(allocator, f) orelse continue;

            if (!emitted) {
                if (self.definesMember(message, "defaults")) {
                    self.res.@"error" = try std.fmt.allocPrint(
                        allocator,
                        "ERROR {s} declares a member named \"defaults\", which conflicts with the generated `defaults` declaration\n",
                        .{fqn.buf},
                    );
                    return;
                }
                try lines.append(allocator,
                    \\
                    \\    /// Default values of fields that are `null` when not set.
                    \\    pub const defaults = struct {
                    \\
                );
                emitted = true;
            }
            // Non-optional type of the field, as used within unions.
            const type_str = try self.getFieldType(allocator, fqn, file, f, features, .value);
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                // Unlike fields, declarations may not shadow primitives.
                "        pub const {f}: {s} = {s};\n",
                .{ std.zig.fmtId(f.name.?), type_str, value },
            ));
        }
        if (emitted) try lines.append(allocator, "    };\n");
    }

    /// Emits the extensions declared in a scope (a file or a message) as
    /// `protobuf.Extension` declarations, and records them for the
    /// `extensions` declaration of their package.
    fn generateExtensions(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        scope_fqn: FullName,
        file: descriptor.FileDescriptorProto,
        extensions: std.ArrayList(descriptor.FieldDescriptorProto),
        scope_features: Features,
    ) !void {
        const package = file.package.?;
        for (extensions.items) |ext| {
            // Extensions resolve their features from their declaration scope.
            // Singular extensions always have explicit presence.
            var features = scope_features.forField(file, .{}, ext);
            if (!isRepeated(ext)) features.field_presence = .EXPLICIT;

            var extendee_field = ext;
            extendee_field.type_name = ext.extendee;
            const extendee = try self.fieldTypeFqn(allocator, scope_fqn, file, extendee_field);
            // The value is stored apart from its scope, so a message type is
            // never self-referential and needs no pointer.
            const element_type = try self.getFieldType(allocator, scope_fqn, file, ext, features, .value);
            const value_type = if (isRepeated(ext))
                element_type
            else
                try std.mem.concat(allocator, u8, &.{ "?", element_type });
            const ftype = try self.getFieldTypeDescriptor(allocator, ext, features);
            const field_desc = if (try self.getFieldFeatures(allocator, .{}, ext, features)) |fs|
                try std.fmt.allocPrint(allocator, "fdf({?d}, {s}, {s})", .{ ext.number, ftype, fs })
            else
                try std.fmt.allocPrint(allocator, "fd({?d}, {s})", .{ ext.number, ftype });
            const default = if (isRepeated(ext)) "null" else if (try formatDefaultValue(allocator, ext)) |value|
                try std.fmt.allocPrint(allocator, "@as({s}, {s})", .{
                    try self.getFieldType(allocator, scope_fqn, file, ext, features, .value),
                    value,
                })
            else
                "null";

            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "\npub const {f} = protobuf.Extension({s}, {s}, {s}, \"{s}.{s}\", {s}, {s});\n",
                .{ std.zig.fmtId(ext.name.?), extendee, value_type, field_desc, scope_fqn.buf, ext.name.?, default, try self.encodeOptions(allocator, file, ext.options) orelse ".{}" },
            ));

            // Reference relative to the package, for the `extensions` list.
            const reference = if (scope_fqn.buf.len == package.len)
                try std.fmt.allocPrint(allocator, "{f}", .{std.zig.fmtId(ext.name.?)})
            else
                try std.fmt.allocPrint(allocator, "{s}.{f}", .{ try escapePath(allocator, scope_fqn.buf[package.len + 1 ..]), std.zig.fmtId(ext.name.?) });
            const entry = try self.package_extensions.getOrPut(package);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            try entry.value_ptr.append(allocator, reference);
        }
    }

    /// Emits `_extensions_info` for a message with extension ranges: the
    /// ranges, which decide the fields kept as extensions when decoding,
    /// whether the extensions use the legacy MessageSet format, and the
    /// options of the ranges, when some have options.
    fn generateExtensionsInfo(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        file: descriptor.FileDescriptorProto,
        message: descriptor.DescriptorProto,
    ) !void {
        if (message.extension_range.items.len == 0) return;
        try lines.append(allocator,
            \\
            \\    pub const _extensions_info = .{
            \\        .ranges = .{
        );
        var range_options: std.ArrayList([]const u8) = .empty;
        var any_options = false;
        for (message.extension_range.items) |range| {
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                " .{{ {?d}, {?d} }},",
                .{ range.start, range.end },
            ));
            const options = try self.encodeOptions(allocator, file, range.options);
            any_options = any_options or options != null;
            try range_options.append(allocator, options orelse ".{}");
        }
        const message_set = if (message.options) |o| o.message_set_wire_format orelse false else false;
        try lines.append(allocator, try std.fmt.allocPrint(
            allocator,
            " }},\n        .message_set = {},\n",
            .{message_set},
        ));
        if (any_options) {
            try lines.append(allocator, try std.fmt.allocPrint(
                allocator,
                "        .range_options = .{{ {s} }},\n",
                .{try std.mem.join(allocator, ", ", range_options.items)},
            ));
        }
        try lines.append(allocator, "    };\n");
    }

    /// Returns the `extensions` declaration listing the extensions of
    /// `package`, or null if it declares none.
    fn packageExtensionsDeclaration(self: *GenerationContext, allocator: std.mem.Allocator, package: []const u8) !?[]const u8 {
        const references = self.package_extensions.get(package) orelse return null;

        // The declaration shares the top-level scope of the package.
        for (self.req.proto_file.items) |file| {
            if (!std.mem.eql(u8, file.package.?, package)) continue;
            var clash = false;
            for (file.message_type.items) |m| clash = clash or std.mem.eql(u8, m.name.?, "extensions");
            for (file.enum_type.items) |e| clash = clash or std.mem.eql(u8, e.name.?, "extensions");
            for (file.extension.items) |x| clash = clash or std.mem.eql(u8, x.name.?, "extensions");
            for (file.service.items) |s| clash = clash or std.mem.eql(u8, s.name.?, "extensions");
            if (clash) {
                self.res.@"error" = try std.fmt.allocPrint(
                    allocator,
                    "ERROR package {s} declares a member named \"extensions\", which conflicts with the generated `extensions` declaration\n",
                    .{package},
                );
                return null;
            }
        }

        return try std.fmt.allocPrint(
            allocator,
            "\n/// Extensions declared in this package, for `protobuf.ExtensionRegistry.init`.\npub const extensions = .{{ {s} }};\n",
            .{try std.mem.join(allocator, ", ", references.items)},
        );
    }

    /// Names of the declarations that every generated message has.
    const reserved_message_members = [_][]const u8{
        "encode",     "decode",     "StreamDecoder", "deinit",      "dupe",
        "jsonDecode", "jsonEncode", "jsonParse",     "_desc_table",
    };

    /// The first generated declaration of `message` that one of its members
    /// is named after, as Zig forbids members sharing a name.
    fn reservedMember(self: *GenerationContext, message: descriptor.DescriptorProto) ?[]const u8 {
        for (reserved_message_members) |reserved| {
            if (self.definesMember(message, reserved)) return reserved;
        }
        return null;
    }

    /// Whether a field, an emitted oneof, a nested message, a nested enum or
    /// an extension of `message` is named `name`.
    fn definesMember(self: *GenerationContext, message: descriptor.DescriptorProto, name: []const u8) bool {
        for (message.field.items) |f| if (std.mem.eql(u8, f.name.?, name)) return true;
        for (message.oneof_decl.items, 0..) |o, i| {
            // Oneofs of a single member, as the ones of proto3 `optional`
            // fields, are not emitted.
            if (self.amountOfElementsInOneofUnion(message, @intCast(i)) <= 1) continue;
            if (std.mem.eql(u8, o.name.?, name)) return true;
        }
        for (message.nested_type.items) |m| if (std.mem.eql(u8, m.name.?, name)) return true;
        for (message.enum_type.items) |e| if (std.mem.eql(u8, e.name.?, name)) return true;
        for (message.extension.items) |x| if (std.mem.eql(u8, x.name.?, name)) return true;
        return false;
    }

    /// Reports that the message `fqn` has a member named like the generated
    /// declaration `name`, unless an error is already reported.
    fn reportMemberClash(self: *GenerationContext, allocator: std.mem.Allocator, fqn: FullName, name: []const u8) !void {
        if (self.res.@"error" != null) return;
        self.res.@"error" = try std.fmt.allocPrint(
            allocator,
            "ERROR {s} declares a member named \"{s}\", which conflicts with the generated `{s}` declaration\n",
            .{ fqn.buf, name, name },
        );
    }

    fn generateServices(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        services: std.ArrayList(descriptor.ServiceDescriptorProto),
        root_path: []const i32,
        service_field_number: i32,
    ) !void {
        for (services.items, 0..) |service, service_i| {
            try lines.append(allocator, "\n");

            // Add service-level leading comment if available
            if (SourceCodeInfo.getRepeatedFieldLocation(
                file,
                root_path,
                service_field_number,
                service_i,
            )) |loc| {
                if (loc.leading_comments) |leading_comments| {
                    try SourceCodeInfo.appendComment(allocator, lines, leading_comments);
                }
            }

            const service_name = service.name.?;

            // Generate single VTable function
            try lines.append(
                allocator,
                try std.fmt.allocPrint(
                    allocator,
                    "pub fn {f}(comptime UserDataType: type, comptime ErrorSet: type) type {{\n",
                    .{std.zig.fmtId(service_name)},
                ),
            );
            try lines.append(allocator, "    return struct {\n");

            // Add service metadata
            try lines.append(
                allocator,
                try std.fmt.allocPrint(
                    allocator,
                    "        pub const package = \"{s}\";\n",
                    .{fqn.buf},
                ),
            );
            try lines.append(
                allocator,
                try std.fmt.allocPrint(
                    allocator,
                    "        pub const service_name = \"{s}\";\n\n",
                    .{service_name},
                ),
            );
            try self.generateServiceOptions(allocator, lines, file, service);

            // Generate vtable fields (function pointers only)
            try self.generateVTableFields(
                allocator,
                lines,
                fqn,
                file,
                service,
                root_path,
                service_field_number,
                service_i,
            );

            try lines.append(allocator, "    };\n");
            try lines.append(allocator, "}\n");
        }
    }

    fn generateVTableFields(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        lines: *std.ArrayList([]const u8),
        fqn: FullName,
        file: descriptor.FileDescriptorProto,
        service: descriptor.ServiceDescriptorProto,
        root_path: []const i32,
        service_field_number: i32,
        service_index: usize,
    ) !void {
        // Build the path for methods within this service
        var method_root_path: std.ArrayList(i32) = .empty;
        defer method_root_path.deinit(allocator);
        try method_root_path.appendSlice(allocator, root_path);
        try method_root_path.append(allocator, service_field_number);
        try method_root_path.append(allocator, @intCast(service_index));

        for (service.method.items, 0..) |method, method_i| {
            // Add method-level leading comment if available
            if (SourceCodeInfo.getRepeatedFieldLocation(
                file,
                method_root_path.items,
                2, // Field number for 'method' in ServiceDescriptorProto
                method_i,
            )) |loc| {
                if (loc.leading_comments) |leading_comments| {
                    try SourceCodeInfo.appendComment(allocator, lines, leading_comments);
                }
            }

            const method_name = method.name.?;
            const input_type = try self.resolveServiceTypeName(allocator, fqn, file, method.input_type.?);
            const output_type = try self.resolveServiceTypeName(allocator, fqn, file, method.output_type.?);
            const client_streaming = method.client_streaming orelse false;
            const server_streaming = method.server_streaming orelse false;

            // Generate function pointer signature based on streaming pattern
            const fn_sig = try self.generateMethodSignature(
                allocator,
                input_type,
                output_type,
                client_streaming,
                server_streaming,
            );

            try lines.append(
                allocator,
                try std.fmt.allocPrint(allocator, "        {f}: {s},\n", .{ std.zig.fmtIdP(method_name), fn_sig }),
            );
        }
    }

    fn generateMethodSignature(
        _: *GenerationContext,
        allocator: std.mem.Allocator,
        input_type: []const u8,
        output_type: []const u8,
        client_streaming: bool,
        server_streaming: bool,
    ) ![]const u8 {
        if (!client_streaming and !server_streaming) {
            // Unary: *const fn(userdata: *UserDataType, request: Request) ErrorSet!Response
            return try std.fmt.allocPrint(
                allocator,
                "*const fn(userdata: *UserDataType, request: {s}) ErrorSet!{s}",
                .{ input_type, output_type },
            );
        } else if (!client_streaming and server_streaming) {
            // Server streaming: *const fn(userdata: *UserDataType, request: Request, writer_queue: *std.Io.Queue(Response)) ErrorSet!void
            return try std.fmt.allocPrint(
                allocator,
                "*const fn(userdata: *UserDataType, request: {s}, writer_queue: *std.Io.Queue({s})) ErrorSet!void",
                .{ input_type, output_type },
            );
        } else if (client_streaming and !server_streaming) {
            // Client streaming: *const fn(userdata: *UserDataType, reader_queue: *std.Io.Queue(Request)) ErrorSet!Response
            return try std.fmt.allocPrint(
                allocator,
                "*const fn(userdata: *UserDataType, reader_queue: *std.Io.Queue({s})) ErrorSet!{s}",
                .{ input_type, output_type },
            );
        } else {
            // Bidirectional streaming: *const fn(userdata: *UserDataType, reader_queue: *std.Io.Queue(Request), writer_queue: *std.Io.Queue(Response)) ErrorSet!void
            return try std.fmt.allocPrint(
                allocator,
                "*const fn(userdata: *UserDataType, reader_queue: *std.Io.Queue({s}), writer_queue: *std.Io.Queue({s})) ErrorSet!void",
                .{ input_type, output_type },
            );
        }
    }

    fn resolveServiceTypeName(
        self: *GenerationContext,
        allocator: std.mem.Allocator,
        _: FullName,
        file: descriptor.FileDescriptorProto,
        type_name: []const u8,
    ) ![]const u8 {
        // Type names in services come with a leading dot (e.g., ".package.MessageType")
        // We need to strip the dot and resolve relative to the current package
        if (type_name.len == 0 or type_name[0] != '.') {
            return type_name; // No leading dot, return as-is
        }

        const fullTypeName = FullName{ .buf = type_name[1..] }; // Strip leading dot

        // Check if it's in the same package
        const filePackage = FullName{ .buf = file.package.? };
        if (fullTypeName.parent()) |parent| {
            if (parent.eql(filePackage)) {
                // Same package, return just the type name
                return try escapePath(allocator, fullTypeName.name().buf);
            }
        }

        // Check if it's in a known imported package
        var parent: ?FullName = fullTypeName.parent();
        while (parent != null) {
            var it = self.known_packages.valueIterator();
            while (it.next()) |value| {
                if (value.eql(parent.?)) {
                    // Found in an imported package
                    const prop = try importAlias(allocator, parent.?.buf);
                    const name = try escapePath(allocator, fullTypeName.buf[parent.?.buf.len + 1 ..]);
                    return try std.fmt.allocPrint(allocator, "{s}.{s}", .{ prop, name });
                }
            }
            parent = parent.?.parent();
        }

        // If not found in any known package, return the full name
        return fullTypeName.buf;
    }

    fn shouldPreserveUnknownFields(self: *GenerationContext, message: descriptor.DescriptorProto) bool {
        if (message.options) |options| {
            if (options.map_entry orelse false) return false;
        }

        return self.preserve_unknown_fields;
    }
};

const FeatureSet = descriptor.FeatureSet;

/// Oldest and newest editions this generator supports. proto2 and proto3 are
/// handled as the legacy editions they correspond to. Editions 2024 and 2026
/// only change features with source retention (naming style, symbol
/// visibility, proto limits), which protoc enforces itself, so the features
/// resolved here are the same from edition 2023 onwards.
const minimum_edition: descriptor.Edition = .EDITION_PROTO2;
const maximum_edition: descriptor.Edition = .EDITION_2026;

/// Fully resolved editions features of a file, message, enum or field.
///
/// protoc only hands plugins the features that were set explicitly, so every
/// element is resolved here: the edition defaults are overridden by the file,
/// then by each enclosing message, then by the element itself.
const Features = struct {
    field_presence: FeatureSet.FieldPresence,
    enum_type: FeatureSet.EnumType,
    repeated_field_encoding: FeatureSet.RepeatedFieldEncoding,
    utf8_validation: FeatureSet.Utf8Validation,
    message_encoding: FeatureSet.MessageEncoding,

    /// Feature defaults of an edition, as specified by descriptor.proto.
    fn defaults(edition: descriptor.Edition) Features {
        const e = @backingInt(edition);
        if (e < @backingInt(descriptor.Edition.EDITION_PROTO3)) return .{
            .field_presence = .EXPLICIT,
            .enum_type = .CLOSED,
            .repeated_field_encoding = .EXPANDED,
            .utf8_validation = .NONE,
            .message_encoding = .LENGTH_PREFIXED,
        };
        return .{
            .field_presence = if (edition == .EDITION_PROTO3) .IMPLICIT else .EXPLICIT,
            .enum_type = .OPEN,
            .repeated_field_encoding = .PACKED,
            .utf8_validation = .VERIFY,
            .message_encoding = .LENGTH_PREFIXED,
        };
    }

    /// Resolved features at the top-level scope of a file.
    fn forFile(file: descriptor.FileDescriptorProto) Features {
        const options_features = if (file.options) |o| o.features else null;
        return defaults(fileEdition(file)).merge(options_features);
    }

    /// Returns the features with the explicitly set ones in `set` applied.
    fn merge(self: Features, set: ?FeatureSet) Features {
        var result = self;
        const s = set orelse return result;
        if (s.field_presence) |v| if (v != .FIELD_PRESENCE_UNKNOWN) {
            result.field_presence = v;
        };
        if (s.enum_type) |v| if (v != .ENUM_TYPE_UNKNOWN) {
            result.enum_type = v;
        };
        if (s.repeated_field_encoding) |v| if (v != .REPEATED_FIELD_ENCODING_UNKNOWN) {
            result.repeated_field_encoding = v;
        };
        if (s.utf8_validation) |v| if (v != .UTF8_VALIDATION_UNKNOWN) {
            result.utf8_validation = v;
        };
        if (s.message_encoding) |v| if (v != .MESSAGE_ENCODING_UNKNOWN) {
            result.message_encoding = v;
        };
        return result;
    }

    /// Resolved features of `field`, declared in `message` whose resolved
    /// features are `self`.
    fn forField(
        self: Features,
        file: descriptor.FileDescriptorProto,
        message: descriptor.DescriptorProto,
        field: descriptor.FieldDescriptorProto,
    ) Features {
        var result = self;
        if (field.oneof_index) |i| {
            const oneof = message.oneof_decl.items[@intCast(i)];
            if (oneof.options) |o| result = result.merge(o.features);
        }
        if (field.options) |o| result = result.merge(o.features);

        // proto2 and proto3 express these features with dedicated syntax.
        if (!std.mem.eql(u8, file.syntax orelse "proto2", "editions")) {
            if (field.label == .LABEL_REQUIRED) result.field_presence = .LEGACY_REQUIRED;
            if (field.proto3_optional orelse false) result.field_presence = .EXPLICIT;
            if (field.type == .TYPE_GROUP) result.message_encoding = .DELIMITED;
            if (field.options) |o| if (o.@"packed") |p| {
                result.repeated_field_encoding = if (p) .PACKED else .EXPANDED;
            };
        }

        // The key and value of a map entry are always considered present, a
        // missing one meaning its zero value.
        if (isMapEntry(message)) result.field_presence = .IMPLICIT;
        return result;
    }
};

fn isMapEntry(message: descriptor.DescriptorProto) bool {
    const options = message.options orelse return false;
    return options.map_entry orelse false;
}

/// Edition of a file, with proto2 and proto3 mapped to their legacy editions.
fn fileEdition(file: descriptor.FileDescriptorProto) descriptor.Edition {
    const syntax = file.syntax orelse "proto2";
    if (std.mem.eql(u8, syntax, "editions")) return file.edition orelse .EDITION_UNKNOWN;
    if (std.mem.eql(u8, syntax, "proto3")) return .EDITION_PROTO3;
    return .EDITION_PROTO2;
}

fn packageToFileName(package: []const u8, output: []u8) []const u8 {
    const result_len = package.len + ".pb.zig".len;
    std.debug.assert(output.len >= result_len);
    for (package, output[0..package.len]) |c, *dest_c| {
        dest_c.* = if (c == '.' or c == '\\') '/' else c;
    }
    @memcpy(output[package.len..result_len], ".pb.zig");
    return output[0..result_len];
}

fn escapeFqn(allocator: std.mem.Allocator, n: []const u8) ![]const u8 {
    var r: []u8 = try allocator.alloc(u8, n.len);
    for (n, 0..) |byte, i| {
        r[i] = switch (byte) {
            '.', '/', '\\' => '_',
            else => byte,
        };
    }
    return r;
}

/// A dotted path of declarations (`Outer.Inner`), each name written as a
/// Zig identifier.
fn escapePath(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    var segments = std.mem.splitScalar(u8, path, '.');
    var first = true;
    while (segments.next()) |segment| {
        if (!first) try out.writer.writeByte('.');
        first = false;
        try out.writer.print("{f}", .{std.zig.fmtId(segment)});
    }
    return out.written();
}

/// Name of the constant that holds the import of `package`.
fn importAlias(allocator: std.mem.Allocator, package: []const u8) ![]const u8 {
    return try std.fmt.allocPrint(allocator, "{f}", .{std.zig.fmtId(try escapeFqn(allocator, package))});
}

/// A line of a proto comment, without the bytes that Zig refuses in a
/// comment: a tab becomes spaces, other control characters are dropped.
fn sanitizeCommentLine(allocator: std.mem.Allocator, line: []const u8) ![]const u8 {
    var needs = false;
    for (line) |c| {
        if (c < 0x20 or c == 0x7f) needs = true;
    }
    if (!needs) return line;
    var out: std.ArrayList(u8) = .empty;
    for (line) |c| {
        if (c == '\t') {
            try out.appendSlice(allocator, "    ");
        } else if (c >= 0x20 and c != 0x7f) {
            try out.append(allocator, c);
        }
    }
    return out.items;
}

fn isRepeated(field: descriptor.FieldDescriptorProto) bool {
    return (field.label orelse return false) == .LABEL_REPEATED;
}

fn isAncestorFqn(ancestor: []const u8, descendant: []const u8) bool {
    return descendant.len > ancestor.len and
        std.mem.startsWith(u8, descendant, ancestor) and
        descendant[ancestor.len] == '.';
}

fn isScalarNumeric(t: descriptor.FieldDescriptorProto.Type) bool {
    return switch (t) {
        .TYPE_DOUBLE,
        .TYPE_FLOAT,
        .TYPE_INT32,
        .TYPE_INT64,
        .TYPE_UINT32,
        .TYPE_UINT64,
        .TYPE_SINT32,
        .TYPE_SINT64,
        .TYPE_FIXED32,
        .TYPE_FIXED64,
        .TYPE_SFIXED32,
        .TYPE_SFIXED64,
        .TYPE_BOOL,
        .TYPE_ENUM,
        => true,
        else => false,
    };
}

fn isPacked(field: descriptor.FieldDescriptorProto, features: Features) bool {
    // Only repeated scalar numeric fields can be packed.
    if (!isScalarNumeric(field.type orelse return false)) return false;
    return features.repeated_field_encoding == .PACKED;
}

/// Whether a singular, non-message field tracks presence, in which case it is
/// generated as an optional (`?T`) field.
fn hasExplicitPresence(field: descriptor.FieldDescriptorProto, features: Features) bool {
    // Fields of a oneof always have explicit presence.
    if (field.oneof_index != null) return true;
    return features.field_presence == .EXPLICIT;
}

// Hex-escapes every non-printable-ASCII byte so generated output does not
// depend on how std.zig.fmtString treats bytes >= 0x80 in a given Zig version.
pub fn formatSliceEscapeImpl(allocator: std.mem.Allocator, str: []const u8) ![]const u8 {
    var writer: std.Io.Writer.Allocating = .init(allocator);
    const w = &writer.writer;
    try w.writeByte('"');
    for (str) |byte| switch (byte) {
        '\t' => try w.writeAll("\\t"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\\' => try w.writeAll("\\\\"),
        '"' => try w.writeAll("\\\""),
        else => if (std.ascii.isPrint(byte))
            try w.writeByte(byte)
        else
            try w.print("\\x{x:0>2}", .{byte}),
    };
    try w.writeByte('"');

    return try writer.toOwnedSlice();
}

test sanitizeCommentLine {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("plain text", try sanitizeCommentLine(arena.allocator(), "plain text"));
    try std.testing.expectEqualStrings(
        "    indented example",
        try sanitizeCommentLine(arena.allocator(), "\tindented\x01 example\x7f"),
    );
}

test escapePath {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Outer.Inner", try escapePath(arena.allocator(), "Outer.Inner"));
    try std.testing.expectEqualStrings("@\"test\".@\"type\"", try escapePath(arena.allocator(), "test.type"));
}

test importAlias {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("google_protobuf", try importAlias(arena.allocator(), "google.protobuf"));
    try std.testing.expectEqualStrings("@\"test\"", try importAlias(arena.allocator(), "test"));
    try std.testing.expectEqualStrings("@\"bool\"", try importAlias(arena.allocator(), "bool"));
}

test "a member named after a generated declaration is reported" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var ctx: GenerationContext = try .init(allocator, .{});

    var flags: descriptor.DescriptorProto = .{ .name = "Flags" };
    try flags.field.append(allocator, .{ .name = "encode", .number = 1 });
    try std.testing.expectEqualStrings("encode", ctx.reservedMember(flags).?);

    var fine: descriptor.DescriptorProto = .{ .name = "Fine" };
    try fine.field.append(allocator, .{ .name = "encoded", .number = 1 });
    // The oneof of a proto3 `optional` field is not emitted: no clash.
    try fine.field.append(allocator, .{ .name = "desc_table", .number = 2, .oneof_index = 0, .proto3_optional = true });
    try fine.oneof_decl.append(allocator, .{ .name = "_desc_table" });
    try std.testing.expectEqual(@as(?[]const u8, null), ctx.reservedMember(fine));
}
