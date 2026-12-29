#include "render.hpp"

#include "lexer.hpp"

#include <cstddef>

namespace markdown_cpp {
namespace {

enum class EscapeMode {
    Text,
    Code,
    Href,
};

void append_escaped_byte(std::string& out, char ch, EscapeMode mode) {
    if (ch == '<') {
        out += "&lt;";
    } else if (ch == '&') {
        out += "&amp;";
    } else if (mode != EscapeMode::Href && ch == '>') {
        out += "&gt;";
    } else if (mode != EscapeMode::Code && ch == '"') {
        out += "&quot;";
    } else if (mode == EscapeMode::Text && ch == '\'') {
        out += "&#39;";
    } else {
        out += ch;
    }
}

std::string escaped(std::string_view s, EscapeMode mode) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        append_escaped_byte(out, ch, mode);
    }
    return out;
}

std::size_t find_from(std::string_view s, std::size_t start, std::string_view needle) {
    return s.find(needle, start);
}

std::size_t link_end(std::string_view s, std::size_t i) {
    const std::size_t rb = find_from(s, i + 1, "]");
    if (rb == std::string_view::npos) {
        return std::string_view::npos;
    }
    if (rb + 1 >= s.size() || s[rb + 1] != '(') {
        return std::string_view::npos;
    }
    const std::size_t rp = find_from(s, rb + 2, ")");
    if (rp == std::string_view::npos) {
        return std::string_view::npos;
    }
    return rp + 1;
}

void append_link(std::string& out, std::string_view s, std::size_t i, std::size_t end) {
    const std::size_t rb = find_from(s, i + 1, "]");
    out += "<a href=\"";
    out += escaped(s.substr(rb + 2, end - rb - 3), EscapeMode::Href);
    out += "\">";
    out += escaped(s.substr(i + 1, rb - i - 1), EscapeMode::Text);
    out += "</a>";
}

std::string render_inline(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    std::size_t i = 0;

    while (i < s.size()) {
        const char ch = s[i];
        bool done = false;

        if (ch == '`') {
            const std::size_t end = find_from(s, i + 1, "`");
            if (end != std::string_view::npos) {
                out += "<code>";
                out += escaped(s.substr(i + 1, end - i - 1), EscapeMode::Code);
                out += "</code>";
                i = end + 1;
                done = true;
            }
        }

        if (!done && ch == '*' && i + 1 < s.size() && s[i + 1] == '*') {
            const std::size_t end = find_from(s, i + 2, "**");
            if (end != std::string_view::npos) {
                out += "<strong>";
                out += escaped(s.substr(i + 2, end - i - 2), EscapeMode::Text);
                out += "</strong>";
                i = end + 2;
                done = true;
            }
        }

        if (!done && ch == '[') {
            const std::size_t next = link_end(s, i);
            if (next != std::string_view::npos) {
                append_link(out, s, i, next);
                i = next;
            } else {
                const std::size_t rb = find_from(s, i + 1, "]");
                if (rb != std::string_view::npos) {
                    out += escaped(s.substr(i, rb - i + 1), EscapeMode::Text);
                    i = rb + 1;
                } else {
                    out += escaped(s.substr(i), EscapeMode::Text);
                    i = s.size();
                }
            }
            done = true;
        }

        if (!done) {
            append_escaped_byte(out, ch, EscapeMode::Text);
            ++i;
        }
    }

    return out;
}

std::string render_header(int level, std::string_view body) {
    const std::string tag = std::to_string(level);
    std::string out;
    out += "<h";
    out += tag;
    out += ">";
    out += escaped(body, EscapeMode::Text);
    out += "</h";
    out += tag;
    out += ">";
    return out;
}

std::string render_list(const std::vector<std::string>& items) {
    std::string out = "<ul>";
    for (const std::string& item : items) {
        out += "\n<li>";
        out += render_inline(item);
        out += "</li>";
    }
    out += "\n</ul>";
    return out;
}

std::string render_block(const Block& block) {
    switch (block.kind) {
    case Block::Kind::Header:
        return render_header(block.level, block.text);
    case Block::Kind::Paragraph:
        return "<p>" + render_inline(block.text) + "</p>";
    case Block::Kind::Code:
        return "<pre><code>" + escaped(block.text, EscapeMode::Code) + "</code></pre>";
    case Block::Kind::List:
        return render_list(block.items);
    }
    return "";
}

} // namespace

std::string render_blocks(const std::vector<Block>& blocks) {
    std::string out;
    for (std::size_t i = 0; i < blocks.size(); ++i) {
        if (i != 0) {
            out += '\n';
        }
        out += render_block(blocks[i]);
    }
    if (!blocks.empty()) {
        out += '\n';
    }
    return out;
}

std::string convert(std::string_view src) {
    const std::vector<std::string> tokens = lex(src);
    const std::vector<Block> blocks = parse_tokens(tokens);
    return render_blocks(blocks);
}

} // namespace markdown_cpp
