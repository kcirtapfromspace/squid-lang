// What all live pictures of this site need from the browser. Squid lists the calls to WebGL 2 (site/src/webgl.sq), and they are made here,
// in that order, as long as the picture is in sight.
export const card = (canvas, more = {}) => canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, powerPreference: 'high-performance', failIfMajorPerformanceCaveat: true, ...more })

export const play = (canvas, gl, squid, giveUp) => {
  const text = new TextDecoder(), made = []
  // When it is over, nobody listens any more.
  const ends = new AbortController(), { signal } = ends
  let over = false, seen = true, asked = 0
  const run = bytes => {
    const from = bytes.byteOffset + 4 + new DataView(bytes.buffer, bytes.byteOffset).getUint32(0, true)
    const real = a => a?.m ? made[a.m] : a?.b ? new Uint8Array(bytes.buffer, from + a.b[0], a.b[1]) : a?.w ? new Uint16Array(bytes.buffer, from + a.w[0], a.w[1] / 2) : a
    for (const [name, to, ...args] of JSON.parse(text.decode(new Uint8Array(bytes.buffer, bytes.byteOffset + 4, from - bytes.byteOffset - 4)))) {
      if (name === 'stop') throw Error('too slow for a live picture')
      if (name === 'size') {
        [canvas.width, canvas.height] = args
        if (gl.drawingBufferWidth !== args[0] || gl.drawingBufferHeight !== args[1]) throw Error(name)
        continue
      }
      const answer = gl[name](...args.map(real))
      if (to > 0) made[to] = answer
      if (to < 0 && answer != -to && !gl.isContextLost()) throw Error(name)
    }
  }
  const stop = () => {
    if (over) return
    over = true
    watch.disconnect()
    ends.abort()
    giveUp()
  }
  const draw = now => run(squid.frame(now, canvas.clientWidth, canvas.clientHeight, devicePixelRatio))
  const next = now => {
    asked = 0
    if (over) return
    try { draw(now) } catch (e) { stop(); throw e }
    ask()
  }
  const ask = () => { if (seen && !asked && !over) asked = requestAnimationFrame(next) }
  const watch = new IntersectionObserver(all => { seen = all.at(-1).isIntersecting; ask() })
  draw(performance.now())
  canvas.addEventListener('webglcontextlost', stop, { signal })
  watch.observe(canvas)
  return { stop, signal, over: () => over }
}

// One pointer holds something, and only that one lets it go. `area` is where it is followed, `target` where it can take hold.
export const follow = (canvas, area, target, squid, live) => {
  const { signal } = live
  let owner = null
  const tell = (kind, e) => {
    const box = canvas.getBoundingClientRect()
    squid.point(kind, e.clientX - box.x, e.clientY - box.y)
  }
  const letGo = e => {
    if (owner === null || e.pointerId !== undefined && e.pointerId !== owner.pointerId) return
    const last = e.pointerId === undefined ? owner : e
    owner = null
    tell(last.pointerType === 'mouse' ? 2 : 3, last)
  }
  area.addEventListener('pointermove', e => { if (owner ? e.pointerId === owner.pointerId : e.isPrimary) tell(0, e) }, { signal })
  area.addEventListener('pointerleave', e => { if (!owner && e.isPrimary) tell(3, e) }, { signal })
  target.addEventListener('pointerdown', e => {
    if (owner || e.button || !e.isPrimary) return
    owner = e
    target.setPointerCapture(e.pointerId)
    tell(1, e)
  }, { signal })
  for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) target.addEventListener(name, letGo, { signal })
  addEventListener('blur', letGo, { signal })
  document.addEventListener('visibilitychange', letGo, { signal })
  target.addEventListener('touchmove', e => { if (e.touches.length === 1 && squid.holds()) e.preventDefault() }, { passive: false, signal })
  target.addEventListener('contextmenu', e => { if (squid.holds()) e.preventDefault() }, { signal })
}
