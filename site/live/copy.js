// "A copy is a copy" on the tour: tells Squid (site/src/colony.sq) which cell somebody presses, and shows what it did. If it cannot run,
// there is the film.
import { card, play } from './gl.js'
import { still, less, near } from './still.js'
const place = document.querySelector('.division'), said = place.querySelector('.ran'), join = place.querySelector('.join'), canvas = document.createElement('canvas')
canvas.ariaHidden = 'true'

const giveUp = () => {
  canvas.remove()
  place.classList.remove('alive')
  still(place)
}

near(place, '300px', async () => {
  if (less.matches) return giveUp()
  try {
    const gl = card(canvas, { alpha: true })
    if (!gl) throw 0
    const squid = await (await import('./colony.js')).default()
    place.prepend(canvas)
    const live = play(canvas, gl, squid, giveUp)
    const show = () => {
      said.innerHTML = squid.ran()
      place.classList.toggle('apart', squid.divided())
      join.disabled = !squid.divided()
    }
    const at = (e, tell) => {
      const box = canvas.getBoundingClientRect()
      return !live.over() && tell(e.clientX - box.x, e.clientY - box.y)
    }
    canvas.addEventListener('pointermove', e => at(e, (x, y) => squid.point(true, x, y)))
    for (const name of ['pointerleave', 'pointercancel']) canvas.addEventListener(name, e => at(e, () => squid.point(false, 0, 0)))
    canvas.addEventListener('click', e => { if (at(e, squid.press)) show() })
    place.querySelector('.some').addEventListener('click', () => { squid.some(); show() })
    join.addEventListener('click', () => { squid.join(); show() })
    show()
    place.classList.add('alive')
    less.addEventListener('change', () => { if (less.matches) live.stop() })
  } catch (e) {
    giveUp()
    if (e) console.warn(e)
  }
})
