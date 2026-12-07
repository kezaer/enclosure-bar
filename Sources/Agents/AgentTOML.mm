#import "AgentTOML.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-literal-operator"
#include "../../Vendor/toml/toml-3.4.0.hpp"
#pragma clang diagnostic pop
#include <set>
#include <sstream>

static constexpr auto serversKey = "mcp_servers";
static constexpr auto serverKey = "enclosure-bar";

// Collect only assignments and headers owned by this table. Its subtables can
// appear later in the file, with unrelated tables in between.
static void collectLines(const toml::table &table, std::set<size_t> &lines) {
    lines.insert(table.source().begin.line);
    for (const auto &[key, value] : table) {
        if (value.is_table() && !value.as_table()->is_inline()) {
            collectLines(*value.as_table(), lines);
        } else {
            for (size_t line = key.source().begin.line; line <= value.source().end.line; ++line)
                lines.insert(line);
        }
    }
}

@implementation EBCodexConfig
+ (NSDictionary<NSString *, NSString *> *)edit:(NSString *)source command:(NSString *)command
                                       action:(NSString *)action error:(NSError **)error {
    try {
        std::string input(source.UTF8String, [source lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
        auto document = toml::parse(input);
        auto servers = document[serversKey];
        if (servers && !servers.is_table()) throw std::runtime_error("Expected a table for mcp_servers.");
        auto entry = servers[serverKey];
        const bool remove = [action isEqualToString:@"remove"];
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        std::set<size_t> omit;
        size_t replaceLine = 0;
        std::ostringstream registration;
        auto escapedCommand = toml::value(std::string(command.UTF8String));
        if (entry) {
            auto current = entry["command"].value<std::string>();
            auto args = entry["args"].as_array();
            if (!current || !args || args->size() != 1 || (*args)[0].value_or(std::string{}) != "mcp" ||
                [@(current->c_str()).lastPathComponent isEqualToString:@"enclosure-bar"] == NO)
                throw std::runtime_error("The name enclosure-bar is used by a different MCP server.");
            result[@"command"] = @(current->c_str());
            if ([action isEqualToString:@"inspect"] || (!remove && *current == command.UTF8String)) return result;
            if (remove) {
                collectLines(*entry.as_table(), omit);
                servers.as_table()->erase(serverKey);
            } else {
                auto region = entry["command"].node()->source();
                replaceLine = region.begin.line;
                for (size_t line = replaceLine; line <= region.end.line; ++line) omit.insert(line);
                entry.as_table()->insert_or_assign("command", escapedCommand);
            }
        } else {
            if (![action isEqualToString:@"install"]) return result;
            if (!servers) document.insert(serversKey, toml::table{});
            document[serversKey].as_table()->insert(serverKey, toml::table{
                {"command", escapedCommand}, {"args", toml::array{"mcp"}}});
            registration << "[mcp_servers.enclosure-bar]\ncommand = " << escapedCommand << "\nargs = [\"mcp\"]\n";
        }

        std::string output;
        size_t number = 1;
        for (size_t start = 0; start < input.size(); ++number) {
            auto end = input.find('\n', start);
            end = end == std::string::npos ? input.size() : end + 1;
            if (number == replaceLine) {
                std::ostringstream assignment;
                assignment << "command = " << escapedCommand << "\n";
                output += assignment.str();
            }
            if (!omit.count(number)) output.append(input, start, end - start);
            start = end;
        }
        if (!registration.str().empty()) {
            if (!output.empty() && output.back() != '\n') output += '\n';
            output += registration.str();
        }
        // Verify the exact semantic edit before accepting any source ranges.
        auto actual = toml::parse(output);
        if (remove && !actual.contains(serversKey) && document[serversKey].as_table()->empty())
            document.erase(serversKey);
        if (actual != document) throw std::runtime_error("Cannot safely edit this MCP table layout.");
        result[@"replacement"] = @(output.c_str());
        return result;
    } catch (const std::exception &exception) {
        if (error) *error = [NSError errorWithDomain:@"EnclosureBar.AgentConfig" code:1
            userInfo:@{NSLocalizedDescriptionKey: @(exception.what())}];
        return nil;
    }
}
@end
