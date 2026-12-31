// The browser's own RegExp, in a thread of its own because nothing can interrupt it.
onmessage = e => {
  const pattern = /^(a+)+$/
  // Short ones first, so that the engine has made its fast code before the clock starts.
  for (let n = 4; n < 14; n++) pattern.test('a'.repeat(n) + '!')
  postMessage('off')
  const start = performance.now()
  pattern.test(e.data)
  postMessage(performance.now() - start)
}
