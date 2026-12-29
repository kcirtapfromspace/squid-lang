#pragma once

#include <string>
#include <string_view>
#include <vector>

namespace markdown_cpp {

std::vector<std::string> lex(std::string_view src);

} // namespace markdown_cpp
