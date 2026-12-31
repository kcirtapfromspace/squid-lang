// Starts the two runners of the race on the front page and tells Squid (site/src/racing.sq) how long the browser took. What the page
// shows then is Squid's. Until the first one is off, and if anything fails, the recorded race is there.
const race = document.querySelector('.race'), tab = document.getElementById('s3'), lanes = race.querySelector('.lanes'), note = race.querySelector('.outcome')
const slider = race.querySelector('input'), counts = document.querySelectorAll('.letters')

const count = n => { for (const c of counts) c.textContent = n }
let runner = null, limit = 0
const halt = () => {
  clearTimeout(limit)
  if (runner) runner.onmessage = runner.onerror = null
  runner?.terminate()
  runner = null
}
const fail = e => {
  halt()
  race.classList.remove('alive')
  count(28)
  console.warn(e)
}

let squid = null
const start = async () => {
  squid ??= await (await import('./racing.js')).default()
  if (!tab.checked) return
  const run = () => {
    halt()
    const n = +slider.value, own = squid.squid(n)
    const show = (seconds, state) => {
      const wide = Math.max(120, lanes.clientWidth - 190)
      lanes.innerHTML = squid.lane('Squid', own, 1, wide) + squid.lane('Your browser', seconds, state, wide)
      note.textContent = state ? squid.outcome(own, seconds, state === 2, wide) : ''
    }
    limit = setTimeout(() => fail('the other runner did not start'), 8000)
    runner = new Worker(new URL('./runner.js', import.meta.url))
    runner.onerror = e => fail(e.message)
    runner.onmessage = e => {
      clearTimeout(limit)
      if (e.data !== 'off') { halt(); return show(e.data / 1000, 1) }
      race.classList.add('alive')
      count(n)
      show(0, 0)
      limit = setTimeout(() => { halt(); show(squid.patience(), 2) }, squid.patience() * 1000)
    }
    runner.postMessage(squid.text(n))
  }
  // While the number changes, no older race may come in under it.
  slider.oninput = () => { halt(); count(slider.value); lanes.textContent = note.textContent = '' }
  slider.onchange = race.querySelector('button').onclick = run
  run()
}

// Nobody runs behind another tab.
const look = () => { if (tab.checked) start().catch(fail); else halt() }
for (const t of document.getElementsByName(tab.name)) t.addEventListener('change', look)
look()
