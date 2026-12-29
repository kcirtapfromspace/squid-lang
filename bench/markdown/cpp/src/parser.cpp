#include "parser.hpp"

#include <string_view>
#include <utility>

namespace markdown_cpp {
namespace {

int header_level(std::string_view line) {
    std::size_t n = 0;
    while (n < line.size() && line[n] == '#') {
        ++n;
    }
    if (n > 0 && n <= 6 && n < line.size() && line[n] == ' ') {
        return static_cast<int>(n);
    }
    return 0;
}

std::string header_body(std::string_view line, int level) {
    const std::size_t start = static_cast<std::size_t>(level) + 1;
    std::size_t end = line.size();
    while (end > start && (line[end - 1] == ' ' || line[end - 1] == '\t')) {
        --end;
    }
    return std::string(line.substr(start, end - start));
}

Block make_header(int level, std::string body) {
    Block block;
    block.kind = Block::Kind::Header;
    block.level = level;
    block.text = std::move(body);
    return block;
}

Block make_paragraph(std::string text) {
    Block block;
    block.kind = Block::Kind::Paragraph;
    block.text = std::move(text);
    return block;
}

Block make_code(std::string code) {
    Block block;
    block.kind = Block::Kind::Code;
    block.text = std::move(code);
    return block;
}

Block make_list(std::vector<std::string> items) {
    Block block;
    block.kind = Block::Kind::List;
    block.items = std::move(items);
    return block;
}

void push_paragraph(std::vector<Block>& blocks, bool& in_para, std::string& para) {
    if (in_para) {
        blocks.push_back(make_paragraph(std::move(para)));
        para.clear();
    }
    in_para = false;
}

void push_list(std::vector<Block>& blocks, bool& in_list, std::vector<std::string>& items) {
    if (in_list) {
        blocks.push_back(make_list(std::move(items)));
        items.clear();
    }
    in_list = false;
}

std::size_t parse_fence(
    const std::vector<std::string>& tokens,
    std::vector<Block>& blocks,
    std::size_t i
) {
    std::string code;
    std::size_t j = i + 1;
    while (j < tokens.size()) {
        const std::string& line = tokens[j];
        if (line == "```") {
            blocks.push_back(make_code(std::move(code)));
            return j;
        }
        code += line;
        code += '\n';
        ++j;
    }
    blocks.push_back(make_code(std::move(code)));
    return tokens.size();
}

bool starts_list_item(std::string_view line) {
    return line.size() >= 2 && line[0] == '-' && line[1] == ' ';
}

} // namespace

std::vector<Block> parse_tokens(const std::vector<std::string>& tokens) {
    std::vector<Block> blocks;
    std::string para;
    bool in_para = false;
    std::vector<std::string> items;
    bool in_list = false;

    std::size_t i = 0;
    while (i < tokens.size()) {
        const std::string& line = tokens[i];

        if (line.empty()) {
            push_paragraph(blocks, in_para, para);
            push_list(blocks, in_list, items);
        } else if (line == "```") {
            push_paragraph(blocks, in_para, para);
            push_list(blocks, in_list, items);
            i = parse_fence(tokens, blocks, i);
        } else {
            const int level = header_level(line);
            if (level != 0) {
                push_paragraph(blocks, in_para, para);
                push_list(blocks, in_list, items);
                blocks.push_back(make_header(level, header_body(line, level)));
            } else if (starts_list_item(line)) {
                push_paragraph(blocks, in_para, para);
                if (!in_list) {
                    in_list = true;
                }
                items.emplace_back(line.data() + 2, line.size() - 2);
            } else {
                push_list(blocks, in_list, items);
                if (in_para) {
                    para += ' ';
                    para += line;
                } else {
                    para = line;
                    in_para = true;
                }
            }
        }

        ++i;
    }

    push_paragraph(blocks, in_para, para);
    if (in_list) {
        blocks.push_back(make_list(std::move(items)));
    }

    return blocks;
}

} // namespace markdown_cpp
