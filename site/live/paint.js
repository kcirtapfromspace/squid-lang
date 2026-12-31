// "Many threads, one picture" on the tour. Browsers call a thread a worker. This starts them, carries the numbers of the cells to and
// fro, and looks at the clock; Squid (site/src/painter.sq) paints, hands out the cells, and draws them. If it cannot run, there are the
// recorded runs.
import { still, less, near } from './still.js'
const place = document.querySelector('.paintings'), figures = [...place.querySelectorAll('figure')], again = document.querySelector('.repaint')

const giveUp = e => {
  for (const h of hands) h.terminate()
  hands.length = 0
  again.hidden = true
  place.classList.remove('alive')
  figures.forEach((f, i) => { f.querySelector('figcaption').innerHTML = recorded[i] })
  still(place)
  if (e) console.warn(e)
}
const recorded = figures.map(f => f.querySelector('figcaption').innerHTML), hands = []

// All of them get warm at the same time, so that the pace is that of a busy machine.
const hire = count => Promise.all(Array.from({ length: count }, () => new Promise((yes, no) => {
  const hand = new Worker(new URL('./hand.js', import.meta.url), { type: 'module' })
  hands.push(hand)
  setTimeout(no, 15000, 'a thread did not start')
  hand.onerror = e => no(e.message)
  hand.onmessage = ({ data: [cell, value] }) => cell === -1 ? yes(value) : no(value)
})))

const paint = (squid, figure, count, side) => new Promise((yes, no) => {
  const drawing = figure.querySelector('svg'), caption = figure.querySelector('figcaption')
  let took = -1
  squid.begin()
  const begin = performance.now()
  const show = () => {
    drawing.insertAdjacentHTML('beforeend', squid.fresh())
    caption.innerHTML = squid.caption(count, took < 0 ? (performance.now() - begin) / 1000 : took)
    if (took < 0) requestAnimationFrame(show)
    else yes()
  }
  hands.slice(0, count).forEach((hand, by) => {
    const give = () => {
      const cell = squid.next()
      if (cell >= 0) hand.postMessage([cell, side])
    }
    hand.onerror = e => no(e.message)
    hand.onmessage = ({ data: [cell, value] }) => {
      if (cell < 0) return no(value)
      if (squid.done(cell, by, value)) took = (performance.now() - begin) / 1000
      give()
    }
    // One to work on, and one so that nobody waits for the post.
    give()
    give()
  })
  requestAnimationFrame(show)
})

near(place, '0px 0px -25%', async () => {
  if (less.matches) return giveUp()
  try {
    const squid = await (await import('./painter.js')).default()
    const counts = figures.map((_, i) => squid.threads(i, navigator.hardwareConcurrency || 1))
    if (!counts[0]) return giveUp()
    const empty = () => figures.forEach((f, i) => {
      f.querySelector('svg').textContent = ''
      f.querySelector('figcaption').innerHTML = squid.caption(counts[i], -1)
    })
    empty()
    place.classList.add('alive')
    const side = squid.side(Math.min(...await hire(Math.max(...counts))))
    const all = async () => {
      again.disabled = true
      empty()
      for (const [i, f] of figures.entries()) await paint(squid, f, counts[i], side)
      again.disabled = false
    }
    again.hidden = false
    again.addEventListener('click', () => all().catch(giveUp))
    await all()
  } catch (e) { giveUp(e) }
})
