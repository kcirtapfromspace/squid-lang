// "Many threads, one picture" on the tour. Browsers call a thread a worker. This starts them, carries the numbers of the cells to and
// fro, and looks at the clock; Squid (site/src/painter.sq) paints, hands out the cells, and draws them. If it cannot run, there are the
// recorded runs. Whoever goes away stops it, and it begins again when they come back.
const place = document.querySelector('.paintings'), figures = [...place.querySelectorAll('figure')], again = document.querySelector('.repaint')
const less = matchMedia('(prefers-reduced-motion:reduce)'), captions = figures.map(f => f.querySelector('figcaption')), recorded = captions.map(c => c.innerHTML)
const PATIENCE = 15000
let squid = null, hands = [], limit = 0, near = false
// Every painting has a number, and what comes late from an earlier one is not heard.
let round = 0, state = 'waits'

const halt = to => {
  round++
  state = to
  clearTimeout(limit)
  for (const h of hands) {
    h.onmessage = h.onerror = null
    h.terminate()
  }
  hands = []
}
const giveUp = e => {
  if (state === 'over') return
  halt('over')
  again.hidden = true
  place.classList.remove('alive')
  captions.forEach((c, i) => { c.innerHTML = recorded[i] })
  for (const n of place.querySelectorAll('noscript')) n.replaceWith(document.createRange().createContextualFragment(n.textContent))
  if (e) console.warn(e)
}
const patient = () => {
  clearTimeout(limit)
  limit = setTimeout(giveUp, PATIENCE, 'a thread does not answer')
}

const run = async () => {
  halt('paints')
  const mine = round
  // For everything that is called from outside: nothing after the end, and no fault gets lost.
  const safe = f => (...all) => {
    if (mine !== round) return
    try { f(...all) } catch (e) { giveUp(e) }
  }
  // All of them get warm at the same time, so that the pace is that of a busy machine.
  const hire = count => new Promise(yes => {
    const paces = []
    patient()
    for (let i = 0; i < count; i++) {
      const hand = new Worker(new URL('./hand.js', import.meta.url), { type: 'module' })
      hands.push(hand)
      hand.onerror = safe(e => giveUp(e.message))
      hand.onmessage = safe(({ data: [cell, value] }) => {
        if (cell !== -1) throw value
        if (paces.push(value) === count) yes(Math.min(...paces))
      })
    }
  })
  const paint = (figure, caption, count, side) => new Promise(yes => {
    const drawing = figure.querySelector('svg'), begin = performance.now()
    let took = -1
    squid.begin()
    const show = safe(() => {
      drawing.insertAdjacentHTML('beforeend', squid.fresh())
      caption.innerHTML = squid.caption(count, took < 0 ? (performance.now() - begin) / 1000 : took)
      if (took < 0) requestAnimationFrame(show)
      else yes()
    })
    hands.slice(0, count).forEach((hand, by) => {
      const give = () => {
        const cell = squid.next()
        if (cell >= 0) hand.postMessage([cell, side])
      }
      hand.onmessage = safe(({ data: [cell, value] }) => {
        if (cell < 0) throw value
        patient()
        if (squid.done(cell, by, value)) took = (performance.now() - begin) / 1000
        give()
      })
      // One to work on, and one so that nobody waits for the post.
      give()
      give()
    })
    requestAnimationFrame(show)
  })
  try {
    squid ??= await (await import('./painter.js')).default()
    if (mine !== round) return
    const counts = figures.map((_, i) => squid.threads(i, navigator.hardwareConcurrency || 1))
    if (!counts[0]) return giveUp()
    figures.forEach((f, i) => {
      f.querySelector('svg').textContent = ''
      captions[i].innerHTML = squid.caption(counts[i], -1)
    })
    place.classList.add('alive')
    again.hidden = false
    again.disabled = true
    const side = squid.side(await hire(Math.max(...counts)))
    for (const [i, f] of figures.entries()) await paint(f, captions[i], counts[i], side)
    halt('done')
    again.disabled = false
  } catch (e) { giveUp(e) }
}

const look = () => {
  const here = near && !document.hidden
  if (here && state === 'waits') run()
  if (!here && state === 'paints') halt('waits')
}
const watch = new IntersectionObserver(all => {
  near = all.at(-1).isIntersecting
  look()
}, { rootMargin: '0px 0px -25%' })
if (less.matches) giveUp()
else watch.observe(place)
document.addEventListener('visibilitychange', look)
less.addEventListener('change', () => { if (less.matches) giveUp() })
again.addEventListener('click', run)
