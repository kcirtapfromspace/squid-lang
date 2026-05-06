all: bin/markdown-asm

bin/markdown-asm: src/main.S
	mkdir -p bin
	clang -arch arm64 -o bin/markdown-asm src/main.S

clean:
	rm -rf bin
