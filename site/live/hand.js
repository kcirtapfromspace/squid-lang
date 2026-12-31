// One thread that paints: site/src/painter.sq.
try {
  const squid = await (await import('./painter.js')).default()
  onmessage = ({ data: [cell, side] }) => postMessage([cell, squid.paint(cell, side)])
  postMessage([-1, squid.warm()])
} catch (e) { postMessage([-2, '' + e]) }
