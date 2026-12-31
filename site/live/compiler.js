// The thread in which the compiler looks at a text: site/src/editor.sq.
try {
  const squid = await (await import('./editor.js')).default()
  onmessage = ({ data: [kind, text] }) => {
    try { postMessage([kind, squid[kind](text)]) } catch (e) { postMessage(['failed', '' + e]) }
  }
  postMessage(['ready'])
} catch (e) { postMessage(['failed', '' + e]) }
