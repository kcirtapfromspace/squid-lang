#pragma once

#include <string>
#include <vector>

namespace markdown_cpp {

struct Block {
    enum class Kind {
        Header,
        Paragraph,
        Code,
        List,
    };

    Kind kind = Kind::Paragraph;
    int level = 0;
    std::string text;
    std::vector<std::string> items;
};

std::vector<Block> parse_tokens(const std::vector<std::string>& tokens);

} // namespace markdown_cpp
