CXX := clang++
CXXFLAGS := -std=c++17 -O2 -Wall -Wextra -Werror
TARGET := bin/markdown-cpp
SOURCES := $(wildcard src/*.cpp)
HEADERS := $(wildcard src/*.hpp)

.PHONY: all clean run

all: $(TARGET)

$(TARGET): $(SOURCES) $(HEADERS) | bin
	$(CXX) $(CXXFLAGS) -o $(TARGET) src/*.cpp

bin:
	mkdir -p bin

run: all
	./$(TARGET)

clean:
	rm -rf bin
