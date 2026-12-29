#include "lexer.hpp"

namespace markdown_cpp {

std::vector<std::string> lex(std::string_view src) {
    std::vector<std::string> tokens;
    std::size_t start = 0;

    while (true) {
        const std::size_t end = src.find('\n', start);
        std::string_view line = end == std::string_view::npos
                                    ? src.substr(start)
                                    : src.substr(start, end - start);
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1);
        }
        tokens.emplace_back(line.data(), line.size());

        if (end == std::string_view::npos) {
            break;
        }
        start = end + 1;
    }

    return tokens;
}

} // namespace markdown_cpp
