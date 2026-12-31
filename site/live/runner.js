// The browser's own RegExp, in a thread of its own because nothing can interrupt it.
onmessage = e => {
  const pattern = /^(a+)+$/
  // Short ones first, so that the engine has made its fast code before the clock starts.
  for (let n = 4; n < 14; n++) pattern.test('a'.repeat(n) + '!')
  postMessage('off')
  // As often as it takes for the clock to tell, as Squid does.
  let rounds = 1, took = 0
  for (;;) {
    const from = performance.now()
    for (let i = 0; i < rounds; i++) pattern.test(e.data)
    took = performance.now() - from
    if (took > 20) break
    rounds *= 2
  }
  postMessage(took / rounds)
}
