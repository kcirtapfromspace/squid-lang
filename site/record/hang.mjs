for (let n = 14; n < 31; n++) {
  const start = performance.now();
  /^(a+)+$/.test("a".repeat(n) + "!");
  const took = performance.now() - start;
  console.log(n, Math.round(took * 1e6));
}
