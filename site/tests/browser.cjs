// Tries what runs live on the front page in real browsers, with Playwright: the water, the editor, the race, the shoal, the colony and the threads.
//   NODE_PATH=... node site/tests/browser.cjs [desktop phone without webkit examples editor race shoal colony threads slow]     AT=http://127.0.0.1:4173 for another address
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
    await page.locator('.hero .startle').focus(); want('the button shows when a key reaches it', await page.locator('.hero .startle').evaluate(b => getComputedStyle(b).opacity) === '1'); await page.keyboard.press('Space')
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
  async examples() {
    const { browser, page, bad } = await open([1440, 900]); await page.goto(at + '/examples/')
    const says = id => page.locator(`section:has(#${id}) .says`)
    const wait = async (id, f) => { await page.locator(`section:has(#${id}) .demo`).scrollIntoViewIfNeeded(); for (let i = 0; i < 80; i++) { if (f(await says(id).innerText())) return true; await page.waitForTimeout(100) } return false }
    want('examples: words are counted', await wait('words', t => /3 {2}deep/.test(t)))
    await page.locator('#words ~ .demo textarea').fill('ink Ink INK sea'); want('examples: and again while one writes', await wait('words', t => /^\s*3 {2}ink\n\s*1 {2}sea$/.test(t)))
    want('examples: a file adds up', await wait('sales', t => /south +125\.25/.test(t)))
    await page.locator('#sales ~ .demo textarea').fill('region,amount\na,1.00\nb,1.O0'); want('examples: a bad amount says where', await wait('sales', t => t.startsWith('error: record 2, `1.O0`')))
    want('examples: a number is found', await wait('search', t => t.includes('15 is at place 2')))
    await page.locator('#search ~ .demo input').fill('4 x'); want('examples: not a number', await wait('search', t => t === '`x` is not a whole number.'))
    want('examples: the list', await wait('tui', t => t.startsWith('> [ ] Read mail')))
    await says('tui').focus(); for (const key of ['ArrowDown', 'Space']) await page.keyboard.press(key)
    want('examples: keys tick off', await wait('tui', t => /> \[x\] Water plants[^]*1 of 3 done/.test(t)))
    const box = await says('tui').boundingBox(); await page.mouse.click(box.x + 90, box.y + box.height - 14 - 1.5 * (box.height - 28) / 4)
    want('examples: so does a click', await wait('tui', t => /> \[x\] Buy tea[^]*2 of 3 done/.test(t)))
    want('examples: Markdown', await wait('markdown', t => t.includes('Squid in your browser')))
    await page.locator('#markdown ~ .demo textarea').fill('**ink** <img src=x onerror=alert(1)>'); want('examples: what one writes stays text', await wait('markdown', t => t.trim() === 'ink <img src=x onerror=alert(1)>') && await says('markdown').locator('strong').count() === 1)
    want('examples: all of them, with what they said', await page.locator('.sample').count() === 11 && await page.locator('.sample .out').count() === 11 && (await page.locator('.sample .out').allInnerTexts()).every(t => t.trim().split('\n').length > 1))
    const links = await page.locator('.more a').evaluateAll(a => a.map(x => x.getAttribute('href'))); want('examples: ten can be changed', links.length === 10)
    for (const link of links) { await page.goto(at + link); want(`examples: ${link} passes`, (await page.locator('.result').innerText()).includes('Check passed')) }
    want('examples: no errors', !bad.length, bad.join(' | ').slice(0, 400)); await browser.close()
    const no = await open([1440, 900], { javaScriptEnabled: false }); await no.page.goto(at + '/examples/')
    want('examples: without scripts only what was recorded', !await no.page.locator('.demo').first().isVisible() && !await no.page.locator('.runs').isVisible()); await no.browser.close()
  },
  async without() {
    const no = await open([1440, 900], { javaScriptEnabled: false }); await visit(no.page)
    want('no script: the film', await no.page.locator('video').count() === 1 && await no.page.locator('object.sea').count() === 1 && await no.page.locator('.hint').first().isVisible()); await no.browser.close()
    const less = await open([1440, 900], { reducedMotion: 'reduce' }); await visit(less.page); const s = await state(less.page)
    want('less motion: a still, no film', !s.alive && !s.canvas && !less.got.some(x => /webm/.test(x)) && !await moves(less.page, sea)); await less.browser.close()
    const later = await open([1440, 900]); await visit(later.page); await later.page.emulateMedia({ reducedMotion: 'reduce' }); await later.page.waitForFunction(() => !document.querySelector('canvas'), null, { timeout: 8000 }).catch(() => {}); await later.page.waitForTimeout(500)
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
      await f.locator('button[value=fix]').click(); await page.waitForTimeout(400); want(who + 'Fix repairs it', /Check passed/.test(await told()) && /!net/.test(await area.inputValue()))
      await area.focus(); await page.keyboard.press((process.platform === 'darwin' ? 'Meta' : 'Control') + '+z'); await page.waitForTimeout(300); want(who + 'and that can be undone', /EFF_MISSING/.test(await told()))
      await area.fill('fn main() !io { print("<b>" + 1) }\n'); await page.waitForTimeout(400); want(who + 'what is written is checked, and is text', /TYP_/.test(await told()) && !await f.locator('.paper b, .result pre b b').count())
      // Half a program at every letter, and one that is nothing but brackets.
      await area.fill(''); await area.pressSequentially('struct P { x: i64 }\nfn f(p: P) !alloc -> i64 { match p.x { 1 => "${"a"}".len(), _ => 0 } }\n', { delay: 12 }); await page.waitForTimeout(400)
      want(who + 'every half of a program', /Check passed/.test(await told()), (await told()).slice(0, 80))
      await area.fill('fn f() -> i64 { ' + '('.repeat(6000)); await page.waitForTimeout(1200); want(who + 'six thousand brackets', /PRS_TOO_DEEP|too much for the compiler/.test(await told()) && await f.locator('body.alive').count() === 1)
      await area.fill('fn main() !io {}\n'); await page.waitForTimeout(500); want(who + 'a warning is no fault', /Check passed.*Warning EFF_UNUSED/.test(await told()))
      // Typed and taken back before the compiler has looked: the marks come again.
      await area.fill('fn f() -> i64 { "a" }\n'); await page.waitForTimeout(400); await area.press('End'); await page.keyboard.type('x'); await page.keyboard.press('Backspace'); await page.waitForTimeout(400); want(who + 'the marks come back', await f.locator('.paper mark').count() === 1)
      // Fix before the check has begun, on something that cannot be repaired: the old answer must not stay.
      await area.fill('fn main() {}\n'); await page.waitForTimeout(400); await f.locator('textarea').evaluate(a => { a.value = 'fn main( {\n'; a.dispatchEvent(new Event('input', { bubbles: true })); a.form.requestSubmit(a.form.querySelector('[value=fix]')) }); await page.waitForTimeout(500); want(who + 'a repair that cannot be made', /PRS_/.test(await told()), (await told()).slice(0, 60))
      await area.fill('fn f() { "' + '${"'.repeat(5000)); await page.waitForTimeout(700); want(who + 'texts in texts in texts', await f.locator('body.alive').count() === 1)
      await area.fill('a'.repeat(30000)); await page.waitForTimeout(400); want(who + 'too much text', /at most 20 kB/.test(await told())); await area.fill('fn main() {\0}\n'); await page.waitForTimeout(400); want(who + 'a zero in the text', /LEX_/.test(await told()))
      want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    // Somebody writes while the compiler is still on its way: nothing is taken from under their hands.
    const slow = await open([1440, 900]); await slow.page.route('**/editor.wasm', async r => { await new Promise(f => setTimeout(f, 1200)); await r.continue() }); await slow.page.goto(at + '/try/', { waitUntil: 'commit' })
    const place = slow.page.locator('textarea'); await place.fill('fn main() {}\n'); await place.focus(); await slow.page.keyboard.press('ArrowRight'); await slow.page.evaluate(() => document.querySelector('textarea').setSelectionRange(3, 3)); await slow.page.waitForSelector('body.alive'); await slow.page.waitForTimeout(300)
    want('it comes while somebody writes', await slow.page.evaluate(() => document.activeElement.tagName === 'TEXTAREA' && document.activeElement.selectionStart === 3) && /Check passed/.test(await slow.page.locator('.result').innerText())); await slow.browser.close()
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
      const first = await end(); want(who + 'both came in', /Squid [\d.]+ [nµ]s Your browser ([\d.]+ (s|ms|µs)|stopped after 5 s)/.test(first), first)
      // Whoever changes their mind in the middle gets the new race only.
      await pick(34); await page.waitForTimeout(150); await pick(22); await page.waitForTimeout(100); const next = await end(); want(who + 'a new race ends the old one', !/stopped/.test(next) && await page.locator('h3 .letters').innerText() === '22', next)
      want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    const lost = await open([1440, 900]); await lost.page.route('**/racing.wasm', r => r.abort()); await visit(lost.page, 500); await lost.page.locator('label[for=s3]').click({ force: true }); await lost.page.waitForTimeout(700)
    want('the module does not come: the recorded race', await lost.page.locator('.recorded').isVisible()); await lost.browser.close()
    const alone = await open([1440, 900]); await alone.page.route('**/runner.js', r => r.abort()); await visit(alone.page, 500); await alone.page.locator('label[for=s3]').click({ force: true }); await alone.page.waitForTimeout(700)
    want('the runner does not come: the recorded race, for 28', await alone.page.locator('.recorded').isVisible() && await alone.page.locator('h3 .letters').innerText() === '28'); await alone.browser.close()
  },
  async shoal() {
    for (const kind of [chromium, webkit]) {
      const { browser, page, bad, got } = await open([1440, 900], {}, kind), who = kind === chromium ? '' : 'WebKit: '
      await visit(page, 700); want(who + 'the shoal waits until somebody comes', !got.some(x => /shoal/.test(x)))
      await page.evaluate(() => scrollTo({ top: document.querySelector('#install').offsetTop, behavior: 'instant' })); await page.waitForSelector('.deep.alive', { timeout: 6000 }); await page.waitForTimeout(700)
      want(who + 'it swims', await moves(page, { x: 900, y: 200, width: 400, height: 400 }))
      await page.mouse.move(900, 300); await page.mouse.down(); await page.waitForTimeout(700); await page.mouse.up(); await page.mouse.move(1200, 500, { steps: 9 })
      const light = async () => page.evaluate(async src => { const i = await createImageBitmap(new Blob([Uint8Array.from(atob(src), x => x.charCodeAt(0))])), c = new OffscreenCanvas(400, 400), g = c.getContext('2d'); g.drawImage(i, 0, 0); let n = 0; for (const x of g.getImageData(0, 0, 400, 400).data) n += x; return n / 480000 }, (await page.screenshot({ clip: { x: 900, y: 200, width: 400, height: 400 } })).toString('base64'))
      await page.mouse.move(20, 20); await page.waitForTimeout(2500); const calm = await light(); await page.locator('.deep .startle').focus(); await page.keyboard.press('Enter'); await page.waitForTimeout(450); const lit = await light(); want(who + 'a flash, with the keyboard', lit > calm * 1.08, calm.toFixed(1) + ' ' + lit.toFixed(1))
      await page.locator('.deep label').nth(1).click(); want(who + 'the text can still be used', await page.locator('.deep .p2').isVisible()); want(who + 'the drawn shoal is not fetched', !got.some(x => /shoal\.svg/.test(x)))
      want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    const phone = await open([390, 844], { deviceScaleFactor: 2, hasTouch: true, isMobile: true }); await visit(phone.page, 300); await phone.page.evaluate(() => scrollTo({ top: document.querySelector('#install').offsetTop, behavior: 'instant' })); await phone.page.waitForSelector('.deep.alive'); await phone.page.touchscreen.tap(300, 120); await phone.page.waitForTimeout(400)
    want('phone: the shoal, and nothing sticks out', await phone.page.evaluate(() => document.documentElement.scrollWidth <= innerWidth) && !phone.bad.length, phone.bad.join(' | ').slice(0, 200)); await phone.browser.close()
    const bare = await open([1440, 900]); await bare.page.route('**/gl.js', r => r.abort()); await visit(bare.page, 400); await bare.page.evaluate(() => scrollTo({ top: document.querySelector('#install').offsetTop, behavior: 'instant' })); await bare.page.waitForTimeout(900)
    want('a part does not come: the drawn shoal', await bare.page.locator('img.shoal').isVisible()); await bare.browser.close()
    const lost = await open([1440, 900]); await lost.page.route('**/shoal.wasm', r => r.abort()); await visit(lost.page, 400); await lost.page.evaluate(() => scrollTo({ top: document.querySelector('#install').offsetTop, behavior: 'instant' })); await lost.page.waitForTimeout(900)
    want('the module does not come: the drawn shoal', await lost.page.locator('img.shoal').isVisible() && !await lost.page.locator('canvas.shoal').count()); await lost.browser.close()
  },
  async colony() {
    for (const kind of [chromium, webkit]) {
      const { browser, page, bad, got } = await open([1440, 900], {}, kind), who = kind === chromium ? '' : 'WebKit: ', ran = async () => (await page.locator('.ran').innerText()).replace(/\s+/g, ' ')
      await page.goto(at + '/tour/', { waitUntil: 'commit' }); await page.waitForSelector('.division.alive'); await page.locator('.division').scrollIntoViewIfNeeded(); const box = await page.locator('.division canvas').boundingBox(), press = (x, y) => page.mouse.click(box.x + box.width * x, box.y + box.height * y)
      want(who + 'one list, two names', /^let b = a One list/.test(await ran()) && await page.locator('.join').isDisabled()); await press(.01, .5); want(who + 'beside the colony nothing is written', /^let b = a One list/.test(await ran()))
      await press(.5, .4); want(who + 'the first write goes to b, and it divides', /b\[\d+\] = \.teal Two lists/.test(await ran())); await page.waitForTimeout(2600); await press(.24, .5); want(who + 'a can be written to', /a\[\d+\] = \.teal Two lists/.test(await ran()))
      await page.locator('.join').click(); want(who + 'and they are one again', /b = a One list/.test(await ran())); await page.locator('.hands button').nth(0).focus(); await page.keyboard.press('Enter'); want(who + 'a, with the keyboard', /a\[\d+\] = \.\w+ Two lists/.test(await ran())); await page.locator('.hands button').nth(1).focus(); await page.keyboard.press('Enter'); want(who + 'b, with the keyboard', /b\[\d+\] = \.\w+ Two lists/.test(await ran()))
      want(who + 'the film is not fetched', !got.some(x => /divi(sion|ded)\.svg/.test(x))); want(who + 'no errors', !bad.length, bad.join(' | ').slice(0, 300)); await browser.close()
    }
    const phone = await open([390, 844], { deviceScaleFactor: 2, hasTouch: true, isMobile: true }); await phone.page.goto(at + '/tour/index.html', { waitUntil: 'commit' }); await phone.page.waitForSelector('.division', { state: 'attached' }); await phone.page.waitForLoadState('load'); await phone.page.evaluate(() => document.querySelector('.division').scrollIntoView({ block: 'center', behavior: 'instant' })); await phone.page.waitForSelector('.division.alive'); await phone.page.waitForTimeout(300)
    const small = await phone.page.locator('.division canvas').boundingBox(); await phone.page.touchscreen.tap(small.x + small.width / 2, small.y + small.height / 2); await phone.page.waitForTimeout(300)
    want('phone, by another address: a tap divides it', /Two lists/.test(await phone.page.locator('.ran').innerText()) && phone.page.url().endsWith('/tour/')); want('phone: nothing sticks out', await phone.page.evaluate(() => document.documentElement.scrollWidth <= innerWidth) && !phone.bad.length, phone.bad.join(' | ').slice(0, 200)); await phone.browser.close()
    const bare = await open([1440, 900]); await bare.page.route('**/gl.js', r => r.abort()); await bare.page.goto(at + '/tour/', { waitUntil: 'commit' }); await bare.page.waitForTimeout(900); want('a part does not come: the film', await bare.page.locator('.division img').isVisible()); await bare.browser.close()
    const lost = await open([1440, 900]); await lost.page.route('**/colony.wasm', r => r.abort()); await lost.page.goto(at + '/tour/', { waitUntil: 'commit' }); await lost.page.waitForTimeout(900)
    want('the module does not come: the film', await lost.page.locator('.division img').isVisible() && !await lost.page.locator('.hands').isVisible()); await lost.browser.close()
    const calm = await open([1440, 900], { reducedMotion: 'reduce' }); await calm.page.goto(at + '/tour/', { waitUntil: 'commit' }); await calm.page.locator('.paintings').scrollIntoViewIfNeeded(); await calm.page.waitForTimeout(900)
    want('less motion: the drawings', await calm.page.locator('.division img').isVisible() && await calm.page.locator('.paintings img').count() === 3 && !calm.got.some(x => /\.wasm/.test(x) && !/water/.test(x)), calm.got.filter(x => /wasm/.test(x)).join(' ')); await calm.browser.close()
  },
  async threads() {
    for (const kind of [chromium, webkit]) {
      const { browser, page, bad, got } = await open([1440, 900], {}, kind), who = kind === chromium ? '' : 'WebKit: ', ready = () => page.waitForFunction(() => { const r = document.querySelector('.repaint'); return !r.hidden && !r.disabled }, null, { timeout: 40000 })
      await page.goto(at + '/tour/', { waitUntil: 'commit' }); await page.waitForTimeout(500); want(who + 'nothing is painted before somebody comes', !got.some(x => /painter/.test(x)))
      await page.locator('.paintings').scrollIntoViewIfNeeded(); await page.locator('#threads .pair').scrollIntoViewIfNeeded(); await ready()
      const cells = await page.locator('.paintings svg').evaluateAll(all => all.map(s => new Set([...s.querySelectorAll('path')].map(p => p.getAttribute('d'))).size)), told = (await page.locator('.paintings figcaption').allInnerTexts()).map(x => x.replace(/\s+/g, ' ')), took = told.map(parseFloat)
      want(who + 'three whole pictures', cells.join() === '1344,1344,1344', cells.join()); want(who + 'then all threads go', page.workers().length === 0, page.workers().length); want(who + 'more threads take less time', took[0] > took[1] && took[1] > took[2] * .9, told.join(' | '))
      await page.locator('.repaint').click(); await page.waitForTimeout(300); want(who + 'it paints again', await page.locator('.repaint').isDisabled() && await page.locator('.paintings svg').nth(2).locator('path').count() === 0)
      await page.evaluate(() => scrollTo({ top: 0, behavior: 'instant' })); await page.waitForTimeout(400); want(who + 'who goes away stops it', page.workers().length === 0, page.workers().length); await page.locator('#threads .pair').scrollIntoViewIfNeeded(); await page.waitForTimeout(200); await ready(); want(who + 'and it begins again', await page.locator('.paintings svg').nth(2).locator('path').count() === 1344)
      want(who + 'no errors', !bad.length && !got.some(x => /threads-\d+\.svg/.test(x)), bad.join(' | ').slice(0, 300)); await browser.close()
    }
    // The first number of the recording, as the page has it before any script has run.
    const first = (await (await fetch(at + '/tour/')).text()).match(/<figcaption><b>(\d+\.\d s)<\/b> one thread/)[1], recorded = new RegExp(first.replace('.', '\\.'))
    const lost = await open([1440, 900]); await lost.page.route('**/hand.js', r => r.abort()); await lost.page.goto(at + '/tour/', { waitUntil: 'commit' }); await lost.page.locator('.paintings').scrollIntoViewIfNeeded(); await lost.page.locator('#threads .pair').scrollIntoViewIfNeeded(); await lost.page.waitForTimeout(1200)
    want('the threads do not come: the recorded runs', await lost.page.locator('.paintings img').count() === 3 && recorded.test(await lost.page.locator('.paintings').innerText()) && await lost.page.locator('.was').isVisible()); await lost.browser.close()
    // One that breaks at its first cell, and one that says nothing more.
    await Promise.all([['breaks', 'postMessage([-2, "broken"])', 1500], ['is silent', 'close()', 17500]].map(async ([what, does, wait]) => {
      const { browser, page } = await open([1440, 900]); await page.route('**/hand.js', r => r.fulfill({ contentType: 'text/javascript', body: 'onmessage = () => ' + does + '; postMessage([-1, 2e-9])' })); await page.goto(at + '/tour/', { waitUntil: 'commit' }); await page.locator('#threads .pair').scrollIntoViewIfNeeded(); await page.waitForTimeout(wait)
      want('a thread ' + what + ': the recorded runs', await page.locator('.paintings img').count() === 3 && recorded.test(await page.locator('.paintings').innerText()) && page.workers().length === 0, (await page.locator('.paintings').innerText()).slice(0, 20)); await browser.close()
    }))
    const front = await open([1440, 900]); await visit(front.page, 300); await front.page.locator('.workers').scrollIntoViewIfNeeded(); await front.page.waitForTimeout(500)
    want('the front page has the recorded ones', await front.page.locator('.workers img').first().evaluate(i => i.naturalWidth > 0 && i.clientWidth > 100)); await front.browser.close()
  },
  async slow() {
    const { browser, page } = await open([1440, 900], {}, chromium, []); await visit(page); const t = Date.now(); let s, fast = 0
    do { await page.waitForTimeout(1500); s = await state(page); fast = await rate(page) } while (s.alive && fast < 28 && Date.now() - t < 30000)
    want('without a graphics card: fewer points, or the film', film(s) || fast >= 28, `${fast} pictures/s after ${Math.round((Date.now() - t) / 1000)} s`); await browser.close()
  },
}
;(async () => { for (const n of process.argv[2] ? process.argv.slice(2) : Object.keys(runs)) try { await runs[n]() } catch (e) { want(n, false, String(e).slice(0, 500)) } })()
