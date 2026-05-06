package main

import (
	"os"
	"strings"
)

var fixtureInputs = []string{
	"examples/markdown/fixtures/hello.md",
	"examples/markdown/fixtures/full.md",
	"examples/markdown/fixtures/edge.md",
}

func actualPath(input string) string {
	return strings.TrimSuffix(input, ".md") + ".actual.html"
}

func resolveFixturePath(path string) string {
	if strings.HasPrefix(path, "examples/markdown/") {
		if _, err := os.Stat("examples/markdown/fixtures"); err == nil {
			return path
		}
		if _, err := os.Stat("../markdown/fixtures"); err == nil {
			return "../markdown/" + strings.TrimPrefix(path, "examples/markdown/")
		}
	}
	return path
}

func convertFile(input string, output string) int {
	src, err := os.ReadFile(resolveFixturePath(input))
	if err != nil {
		return 1
	}
	html := convert(src)
	if err := os.WriteFile(resolveFixturePath(output), html, 0o644); err != nil {
		return 2
	}
	return 0
}

func runFixtures() int {
	for _, input := range fixtureInputs {
		if code := convertFile(input, actualPath(input)); code != 0 {
			return code
		}
	}
	return 0
}

func runBig() int {
	input := "examples/markdown/fixtures/big.md"
	return convertFile(input, actualPath(input))
}

func main() {
	code := 0
	if os.Getenv("MARKDOWN_BIG") == "1" {
		code = runBig()
	} else {
		code = runFixtures()
	}
	if code != 0 {
		os.Exit(code)
	}
}
