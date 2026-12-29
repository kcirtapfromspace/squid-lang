#pragma once

#include "parser.hpp"

#include <string>
#include <string_view>
#include <vector>

namespace markdown_cpp {

std::string render_blocks(const std::vector<Block>& blocks);
std::string convert(std::string_view src);

} // namespace markdown_cpp
