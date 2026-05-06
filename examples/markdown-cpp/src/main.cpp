#include "render.hpp"

#include <cstdlib>
#include <exception>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace {

class FileError : public std::runtime_error {
public:
    FileError(int exit_code, const std::string& message)
        : std::runtime_error(message), exit_code_(exit_code) {}

    int exit_code() const {
        return exit_code_;
    }

private:
    int exit_code_;
};

bool file_exists(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    return file.good();
}

std::string fixture_dir() {
    const std::vector<std::string> dirs = {
        "examples/markdown/fixtures/",
        "../markdown/fixtures/",
    };
    for (const std::string& dir : dirs) {
        if (file_exists(dir + "hello.md")) {
            return dir;
        }
    }
    return dirs.front();
}

std::string read_file(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        throw FileError(1, "failed to open input: " + path);
    }
    std::string data(
        (std::istreambuf_iterator<char>(in)),
        std::istreambuf_iterator<char>()
    );
    if (in.bad()) {
        throw FileError(1, "failed to read input: " + path);
    }
    return data;
}

void write_file(const std::string& path, const std::string& data) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!out) {
        throw FileError(2, "failed to open output: " + path);
    }
    out.write(data.data(), static_cast<std::streamsize>(data.size()));
    if (!out) {
        throw FileError(2, "failed to write output: " + path);
    }
}

int convert_file(const std::string& input, const std::string& output) {
    const std::string src = read_file(input);
    const std::string html = markdown_cpp::convert(src);
    write_file(output, html);
    return 0;
}

bool throughput_mode() {
    const char* value = std::getenv("MARKDOWN_BIG");
    return value != nullptr && std::string_view(value) == "1";
}

int run() {
    const std::string dir = fixture_dir();
    if (throughput_mode()) {
        return convert_file(dir + "big.md", dir + "big.actual.html");
    }

    for (std::string_view name : {"hello", "full", "edge"}) {
        const std::string base(name);
        const int rc = convert_file(dir + base + ".md", dir + base + ".actual.html");
        if (rc != 0) {
            return rc;
        }
    }

    return 0;
}

} // namespace

int main() {
    try {
        return run();
    } catch (const FileError& err) {
        std::cerr << err.what() << '\n';
        return err.exit_code();
    } catch (const std::exception& err) {
        std::cerr << "unexpected error: " << err.what() << '\n';
        return 3;
    } catch (...) {
        std::cerr << "unexpected non-standard exception\n";
        return 3;
    }
}
