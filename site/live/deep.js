// Starts the live shoal at the bottom of the front page (site/src/shoal.sq) for those who come that far. If it cannot run, there is the
// drawn one.
import { card, play, follow } from './gl.js'
import { still, less, near } from './still.js'
const place = document.querySelector('.deep'), canvas = document.createElement('canvas')
canvas.className = 'shoal'
canvas.ariaHidden = 'true'

const giveUp = () => {
  canvas.remove()
  place.classList.remove('alive')
  still(place)
}

near(place, '700px', async () => {
  if (less.matches) return giveUp()
  try {
    const gl = card(canvas, { antialias: true })
    if (!gl) throw 0
    const squid = await (await import('./shoal.js')).default()
    place.prepend(canvas)
    const live = play(canvas, gl, squid, giveUp)
    place.classList.add('alive')
    follow(canvas, place, canvas, squid, live)
    less.addEventListener('change', () => { if (less.matches) live.stop() })
  } catch (e) {
    giveUp()
    if (e) console.warn(e)
  }
})
