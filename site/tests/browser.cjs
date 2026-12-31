// Tries what runs live on the front page in real browsers, with Playwright: the water, the editor and the race.
//   NODE_PATH=... node site/tests/browser.cjs [desktop phone without webkit slow editor race]     AT=http://127.0.0.1:4173 for another address
const { chromium, webkit } = require('playwright-core')
const at = process.env.AT || 'http://127.0.0.1:4173'
const want = (what, ok, more = '') => { console.log(ok ? 'ok  ' : 'FAIL', what, more); if (!ok) process.exitCode = 1 }
const card = ['--use-angle=' + (process.platform === 'darwin' ? 'metal' : 'gl'), '--enable-gpu', '--ignore-gpu-blocklist']

async function open(size, more = {}, kind = chromium, args = card) {
  const browser = await kind.launch(kind === chromium ? { args, executablePath: process.env.CHROMIUM } : {})
  const page = await (await browser.newContext({ viewport: { width: size[0], height: size[1] }, ...more })).newPage(), bad = [], got = []
  page.on('console', m => ['error', 'warning'].includes(m.type()) && bad.push(m.text()))
  page.on('pageerror', e => bad.push('' + e))
  page.on('request', r => got.push(new URL(r.url()).pathname))
  return { browser, page, bad, got }
}
const visit = async (page, wait = 1200) => { await page.goto(at, { waitUntil: 'commit' }); await page.waitForTimeout(wait) }
const state = page => page.evaluate(() => ({
  alive: document.querySelector('.hero').classList.contains('alive'), canvas: document.querySelectorAll('canvas').length, video: document.querySelectorAll('video').length,
  squid: document.querySelectorAll('object.sea').length, over: document.documentElement.scrollWidth - innerWidth, y: scrollY,
  hints: [...document.querySelectorAll('.hint')].filter(x => x.offsetWidth).map(x => x.innerText).join('/'),
}))
const film = s => !s.alive && !s.canvas && s.video === 1 && s.squid === 1 && /ink/.test(s.hints)
const moves = async (page, clip) => { const a = await page.screenshot({ clip }); await page.waitForTimeout(400); return !a.equals(await page.screenshot({ clip })) }
const sea = { x: 1000, y: 300, width: 300, height: 300 }
const rate = page => page.evaluate(() => new Promise(done => { let n = 0; const t = performance.now(), f = () => performance.now() - t > 1500 ? done(Math.round(n / 1.5)) : (n++, requestAnimationFrame(f)); f() }))
// How many pictures are drawn in half a second.
const drawn = page => page.evaluate(() => new Promise(done => {
  const p = WebGL2RenderingContext.prototype, old = p.generateMipmap; let n = 0
  p.generateMipmap = function (x) { n++; return old.call(this, x) }
  setTimeout(() => { p.generateMipmap = old; done(n / 2) }, 500)
}))

const runs = {
  async desktop() {
    const { browser, page, bad, got } = await open([1440, 900])
    await visit(page); let s = await state(page)
    want('live, and neither the film nor the drawn squid is fetched', s.alive && s.canvas === 1 && !s.video && !got.some(x => /webm|squid\.svg|splash/.test(x)), s.hints)
    want('it moves', await moves(page, sea))
    await page.locator('.startle').focus(); want('the button shows when a key reaches it', await page.locator('.startle').evaluate(b => getComputedStyle(b).opacity) === '1'); await page.keyboard.press('Space')
    await page.setViewportSize({ width: 1000, height: 700 }); await page.waitForTimeout(300)
    want('follows the window', await page.evaluate(() => { const c = document.querySelector('canvas'); return Math.abs(c.width / c.height - c.clientWidth / c.clientHeight) < 0.01 }))
    const on = await drawn(page); await page.evaluate(() => scrollTo({ top: 3000, behavior: 'instant' })); await page.waitForTimeout(300); const off = await drawn(page)
    want('rests out of sight', on > 10 && off === 0, `${on} ${off}`)
    await page.evaluate(() => scrollTo({ top: 0, behavior: 'instant' })); await page.waitForTimeout(300); want('goes on afterwards', await drawn(page) > 10)
    // The right button, a button that comes up elsewhere, a window that loses the focus.
    await page.mouse.move(700, 500); await page.mouse.down({ button: 'right' }); await page.mouse.up({ button: 'right' }); await page.mouse.down(); await page.waitForTimeout(500); await page.evaluate(() => dispatchEvent(new Event('blur'))); await page.mouse.up(); await page.waitForTimeout(200)
    want('no errors', !bad.length, bad.join(' | ').slice(0, 400))
    await page.evaluate(() => document.querySelector('canvas').getContext('webgl2').getExtension('WEBGL_lose_context').loseContext()); await page.waitForTimeout(600)
    want('the film when the graphics card gives up', film(await state(page))); await browser.close()
  },
  async phone() {
    const { browser, page, bad } = await open([390, 844], { deviceScaleFactor: 3, hasTouch: true, isMobile: true })
    await visit(page); const s = await state(page); want('phone: live, nothing sticks out', s.alive && s.over <= 0, s.hints)
    await page.evaluate(() => scrollTo({ top: 240, behavior: 'instant' })); await page.waitForTimeout(200)
    const c = await page.context().newCDPSession(page), touch = (type, x, y) => c.send('Input.dispatchTouchEvent', { type, touchPoints: type === 'touchEnd' ? [] : [{ x, y }] })
    const box = await page.locator('canvas').boundingBox(), x = 250, y = box.y + 200, y0 = await page.evaluate(() => scrollY)
    await touch('touchStart', x, y); await page.waitForTimeout(700)
    for (let i = 1; i < 15; i++) { await touch('touchMove', x - i * 3, y - i * 8); await page.waitForTimeout(16) }
    const held = await page.evaluate(() => scrollY); await touch('touchEnd'); want('phone: holding does not scroll', held === y0); await page.waitForTimeout(500)
    await touch('touchStart', x, y); for (let i = 1; i < 15; i++) { await touch('touchMove', x, y - i * 10); await page.waitForTimeout(16) } await touch('touchEnd'); await page.waitForTimeout(500)
    want('phone: a swipe scrolls', await page.evaluate(() => scrollY) > y0 + 40); want('phone: no errors', !bad.length, bad.join(' | ').slice(0, 400)); await browser.close()
  },
  async without() {
    const no = await open([1440, 900], { javaScriptEnabled: false }); await visit(no.page)
    want('no script: the film', await no.page.locator('video').count() === 1 && await no.page.locator('object.sea').count() === 1 && await no.page.locator('.hint').first().isVisible()); await no.browser.close()
    const less = await open([1440, 900], { reducedMotion: 'reduce' }); await visit(less.page); const s = await state(less.page)
    want('less motion: a still, no film', !s.alive && !s.canvas && !less.got.some(x => /webm/.test(x)) && !await moves(less.page, sea)); await less.browser.close()
    const later = await open([1440, 900]); await visit(later.page); await later.page.emulateMedia({ reducedMotion: 'reduce' }); await later.page.waitForTimeout(500)
    want('less motion, asked for later', !(await state(later.page)).canvas && !await moves(later.page, sea)); await later.browser.close()
    const lost = await open([1440, 900]); await lost.page.route('**/water.wasm', r => r.abort()); await visit(lost.page); want('the module does not come: the film', film(await state(lost.page))); await lost.browser.close()
    const loader = await open([1440, 900]); await loader.page.route('**/water.js', r => r.abort()); await visit(loader.page); want('the loader does not come: the film', film(await state(loader.page))); await loader.browser.close()
    const old = await open([1440, 900]); await old.page.addInitScript(() => { HTMLCanvasElement.prototype.getContext = () => null }); await visit(old.page); want('no WebGL 2: the film', film(await state(old.page))); await old.browser.close()
  },
  async webkit() {
    const { browser, page, bad, got } = await open([1440, 900], {}, webkit); await visit(page, 2000)
    await page.mouse.move(1000, 600); await page.mouse.move(1290, 640, { steps: 20 }); await page.mouse.down(); await page.waitForTimeout(900); await page.mouse.move(1230, 430, { steps: 10 }); await page.mouse.up()
    want('WebKit: live', (await state(page)).alive && !bad.length && got.filter(x => /wasm/.test(x)).length === 1, `${await rate(page)} pictures/s ${bad.join(' | ').slice(0, 300)}`); await browser.close()
  },
  async editor() {
    for (const kind of [chromium, webkit]) {
      const { browser, page, bad, got } = await open([1440, 900], {}, kind), who = kind === chromium ? '' : 'WebKit: '
      await visit(page, 500); want(who + 'the compiler waits until somebody comes', !got.some(x => /editor/.test(x)))
      await page.evaluate(() => scrollTo({ top: document.querySelector('#try').offsetTop, behavior: 'instant' }))
      const f = await (await page.waitForSelector('iframe.try')).contentFrame(), area = f.locator('textarea'), told = async () => (await f.locator('.result').innerText()).replace(/\s+/g, ' ')
      await f.waitForSelector('body.alive', { timeout: 9000 })
      want(who + 'the fault stands there and is marked', /EFF_MISSING/.test(await told()) && await f.locator('.paper mark').innerText() === 'send')
      await f.locator('button[value=fix]').click(); want(who + 'Fix repairs it', /Check passed/.test(await told()) && /!net/.test(await area.inputValue()))
      await area.focus(); await page.keyboard.press((process.platform === 'darwin' ? 'Meta' : 'Control') + '+z'); await page.waitForTimeout(300); want(who + 'and that can be undone', /EFF_MISSING/.test(await told()))
      await area.fill('fn main() !io { print("<b>" + 1) }\n'); await page.waitForTimeout(400); want(who + 'what is written is checked, and is text', /TYP_/.test(await told()) && !await f.locator('.paper b, .result pre b b').count())
      // Half a program at every letter, and one that is nothing but brackets.
      await area.fill(''); await area.pressSequentially('struct P { x: i64 }\nfn f(p: P) -> i64 { match p.x { 1 => "${"a"}".len(), _ => 0 } }\n', { delay: 12 }); await page.waitForTimeout(400)
      want(who + 'every half of a program', /Check passed/.test(await told()), (await told()).slice(0, 80))
      await area.fill('fn f() -> i64 { ' + '('.repeat(6000)); await page.waitForTimeout(900); want(who + 'six thousand brackets', await f.locator('textarea').count() === 1 && (await told()).length > 0, (await told()).slice(0, 60))
      want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    const lost = await open([1440, 900]); await lost.page.route('**/editor.wasm', r => r.abort()); await lost.page.goto(at + '/try/', { waitUntil: 'commit' }); await lost.page.waitForTimeout(900)
    await lost.page.locator('button[value=fix]').click(); await lost.page.waitForTimeout(1500)
    want('the compiler does not come: the server checks', /Check passed/.test(await lost.page.locator('.result').innerText()) && !/browser/.test(await lost.page.locator('.result').innerText())); await lost.browser.close()
  },
  async race() {
    for (const kind of [chromium, webkit]) {
      const { browser, page, bad } = await open([1440, 900], {}, kind), who = kind === chromium ? '' : 'WebKit: '
      await visit(page, 500); await page.evaluate(() => scrollTo({ top: document.querySelector('#speed').offsetTop, behavior: 'instant' }))
      want(who + 'the recorded race until then', !await page.locator('.race.alive').count()); await page.locator('label[for=s3]').click()
      const end = async () => { await page.waitForFunction(() => document.querySelector('.outcome').textContent, null, { timeout: 9000 }); return (await page.locator('.lanes').innerText() + ' ' + await page.locator('.outcome').innerText()).replace(/\s+/g, ' ') }
      const pick = n => page.locator('#letters').evaluate((x, n) => { x.value = n; x.dispatchEvent(new Event('input')); x.dispatchEvent(new Event('change')) }, n)
      const first = await end(); want(who + 'both came in', /Squid \d+ [nµ]s Your browser [\d.]+ (s|ms|µs)/.test(first), first)
      // Whoever changes their mind in the middle gets the new race only.
      await pick(34); await page.waitForTimeout(150); await pick(22); await page.waitForTimeout(100); const next = await end(); want(who + 'a new race ends the old one', !/stopped/.test(next) && await page.locator('h3 .letters').innerText() === '22', next)
      want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    const lost = await open([1440, 900]); await lost.page.route('**/racing.wasm', r => r.abort()); await visit(lost.page, 500); await lost.page.locator('label[for=s3]').click({ force: true }); await lost.page.waitForTimeout(700)
    want('the module does not come: the recorded race', await lost.page.locator('.recorded').isVisible()); await lost.browser.close()
  },
  async slow() {
    const { browser, page } = await open([1440, 900], {}, chromium, []); await visit(page); const t = Date.now(); let s, fast = 0
    do { await page.waitForTimeout(1500); s = await state(page); fast = await rate(page) } while (s.alive && fast < 28 && Date.now() - t < 30000)
    want('without a graphics card: fewer points, or the film', film(s) || fast >= 28, `${fast} pictures/s after ${Math.round((Date.now() - t) / 1000)} s`); await browser.close()
  },
}
;(async () => { for (const n of process.argv[2] ? process.argv.slice(2) : Object.keys(runs)) try { await runs[n]() } catch (e) { want(n, false, String(e).slice(0, 500)) } })()
