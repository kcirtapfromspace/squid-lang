// Starts the live water of the front page. A browser lets nothing but JavaScript start WebAssembly, or speak to the graphics card. So this
// carries messages and decides nothing: Squid (site/src/water.sq) is told the time and where the pointer is, and answers with the calls
// to make. `water.js`, which loads it, is written by squidc.
const hero = document.querySelector('.hero'), scene = hero.querySelector('.scene'), film = scene.querySelector('noscript'), button = scene.querySelector('.startle')
const canvas = document.createElement('canvas'), less = matchMedia('(prefers-reduced-motion:reduce)')

// What everybody sees who has no script: the film, and the squid as a drawing.
const giveUp = () => {
  canvas.remove()
  hero.classList.remove('alive')
  if (film.isConnected) film.replaceWith(document.createRange().createContextualFragment(film.textContent))
}

try {
  if (less.matches) throw 0
  const { card, play, follow } = await import('./gl.js'), gl = card(canvas)
  if (!gl) throw 0
  const squid = await (await import('./water.js')).default()
  if (less.matches) throw 0
  canvas.setAttribute('role', 'img')
  canvas.setAttribute('aria-label', 'Clear water with a squid in it. It follows the pointer.')
  film.before(canvas)
  const live = play(canvas, gl, squid, giveUp), { signal } = live
  hero.classList.add('alive')
  follow(canvas, hero, canvas, squid, live)
  button.addEventListener('click', () => squid.startle(), { signal })
  // Whoever asks for less motion gets the still at once. For more, load the page again.
  less.addEventListener('change', () => { if (less.matches) live.stop() }, { signal })
} catch (e) {
  giveUp()
  if (e) console.warn(e)
}
