// Starts the two runners of the race on the front page and tells Squid (site/src/racing.sq) how long the browser took. What the page
// shows then is Squid's. Until all of it has loaded, the recorded race is there.
const race = document.querySelector('.race'), tab = document.getElementById('s3'), lanes = race.querySelector('.lanes'), note = race.querySelector('.outcome')
const slider = race.querySelector('input'), counts = document.querySelectorAll('.letters')

const start = async () => {
  const squid = await (await import('./racing.js')).default()
  let runner = null, limit = 0, round = 0
  const wide = () => Math.max(120, lanes.clientWidth - 190)
  const count = () => { for (const c of counts) c.textContent = slider.value }
  const run = () => {
    runner?.terminate()
    clearTimeout(limit)
    count()
    const n = +slider.value, me = ++round, own = squid.squid(n), first = squid.lane('Squid', own, 1, wide())
    const show = (seconds, state) => { lanes.innerHTML = first + squid.lane('Your browser', seconds, state, wide()) }
    const done = (seconds, stopped) => {
      if (me !== round) return
      clearTimeout(limit)
      runner.terminate()
      runner = null
      show(seconds, stopped ? 2 : 1)
      note.textContent = squid.outcome(n, own, seconds, stopped, wide())
    }
    note.textContent = ''
    runner = new Worker(new URL('./runner.js', import.meta.url))
    runner.onmessage = e => {
      if (me !== round) return
      if (e.data === 'off') {
        show(0, 0)
        limit = setTimeout(() => done(squid.patience(), true), squid.patience() * 1000)
      } else done(e.data / 1000, false)
    }
    runner.onerror = e => { if (me === round) { runner = null; race.classList.remove('alive'); console.warn(e.message) } }
    runner.postMessage(squid.text(n))
  }
  race.classList.add('alive')
  slider.addEventListener('input', count)
  slider.addEventListener('change', run)
  race.querySelector('button').addEventListener('click', run)
  run()
}

const begin = () => {
  if (!tab.checked) return
  tab.removeEventListener('change', begin)
  start().catch(e => { race.classList.remove('alive'); console.warn(e) })
}
tab.addEventListener('change', begin)
begin()
