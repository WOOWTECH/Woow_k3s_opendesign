// Run against an isolated OpenDesign with ttyd, Agent Connect and MCP enabled.
// page is an authenticated Playwright Page, go opens a plugin and waits for its UI.
const assert = require('node:assert/strict');
exports.layout = async (page, go) => {
  for (const width of [1440, 801, 800, 390, 320]) {
    await page.setViewportSize({width, height: 880});
    let expected;
    for (const id of ['mcp', 'omnigent', 'paseo', 'terminal']) {
      await go(id);
      const mobile = width <= 800;
      const item = page.locator(mobile ? '#od-plugin-menu' : '#od-plugin-nav [data-od-target="home"]');
      // OD animates an ancestor when entering Settings. Measure the final
      // layout, including any accidental transforms that persist afterwards.
      await item.click({trial:true});
      await item.evaluate(async el => {
        const animations = [];
        for (let node = el; node; node = node.parentElement) {
          for (const a of node.getAnimations()) {
            if (a.playState === 'running' && Number.isFinite(a.effect?.getComputedTiming().endTime)) animations.push(a.finished);
          }
        }
        await Promise.allSettled(animations);
      });
      const first = await item.boundingBox();
      const row = [first.x, first.y, first.height];
      if (!mobile) row.push(first.width);
      // Match OpenDesign Settings chrome, insets and reading width.
      assert.deepEqual(row.slice(0,3), [10, 56, mobile ? 44 : 36], id + ' navigation');
      const surface = page.locator(({paseo:'main', mcp:'#app', terminal:'#od-terminal-tools',
        omnigent:'.settings-content'})[id]).first();
      const frame = await surface.boundingBox();
      assert.equal(frame.x, mobile ? 0 : 284, id + ' content left');
      assert.equal(frame.width, mobile ? width : width - 296, id + ' content width');
      assert.equal(frame.y, mobile ? 130 : 56, id + ' content top');
      if (id !== 'terminal') {
        const firstSection = page.locator(({mcp:'.shell nav', paseo:'.sign-in',
          omnigent:'[data-testid=omnigent-integration-section]'})[id]);
        const section = await firstSection.boundingBox();
        const available = frame.width - (mobile ? 38 : 50);
        assert.equal(section.width, Math.min(992, available), id + ' column width');
        assert.equal(section.x, frame.x + (frame.width - section.width) / 2, id + ' centered');
        if (id === 'mcp') {
          const rows = await firstSection.locator('a').evaluateAll(links => links.map(a => a.offsetTop));
          assert.equal(rows.length, 4);
          assert.equal(new Set(rows).size, 1, 'MCP navigation stays in one row');
        } else {
          const field = page.locator(id === 'paseo' ? '#provider' : '[data-testid=omnigent-integration-section] select').first();
          assert.equal(await field.evaluate(el => el.offsetHeight), 48, id + ' selector height');
          if (mobile) assert.equal(await field.evaluate(el => getComputedStyle(el).fontSize), '16px');
        }
      }
      if (id === 'paseo') {
        await page.locator('#accounts-title').evaluate(e => e.scrollIntoView({block:'start'}));
        assert.equal((await surface.boundingBox()).y, frame.y, 'model settings scroll inside the frame');
      }
      expected ||= row;
      console.log(id, width, row);
      assert.deepEqual(row, expected, id + ' has the same navigation geometry at ' + width);
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      if (id === 'omnigent') {
        const card = page.getByTestId('omnigent-integration-section');
        assert.equal(await card.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(255, 255, 255)');
        if (mobile) {
          await item.click();
          await page.keyboard.press('Escape');
          await page.locator('#od-plugin-drawer').waitFor({state:'hidden'});
        }
        await page.locator('#settings-sidebar .settings-nav-item:not(.active)').first().click();
        await page.locator('#od-plugin-shell').waitFor({state:'detached'});
        await page.getByTestId('settings-nav-omnigent').click();
        await card.waitFor();
        assert.equal(await page.locator('#od-plugin-shell').count(), 1);
      }
    }
  }
};

exports.accounts = async (page, go) => {
  let providers = [
    {provider:'claude', authentication:'authorized'},
    {provider:'codex', authentication:'login_required'},
    {provider:'pi', status:'available'},
  ];
  const route = '**/api/paseo-bridge';
  await page.route(route, r => r.fulfill({json:{schemaVersion:1, version:'0.17.5', phase:'running',
    pluginInstalled:true, daemon:{running:true, reachable:true}, providers}}));
  try {
    await page.setViewportSize({width:1440,height:880});
    await go('paseo');
    const states = page.locator('.provider-list li > span');
    const colors = () => states.evaluateAll(els => els.map(e => getComputedStyle(e).backgroundColor));
    assert.deepEqual(await states.allTextContents(), ['已確認帳號授權','需要官方登入','工具可用；帳號授權待確認']);
    const before = await colors();
    assert.equal(new Set(before).size, 3, 'authorized, sign-in and pending badges should differ');
    assert(!before.includes('rgba(0, 0, 0, 0)'));
    if (process.env.OD_QA_SHOTS) await page.screenshot({path:process.env.OD_QA_SHOTS+'/account-examples.png'});
    providers = [{provider:'claude',status:'unavailable'}, {provider:'codex',authentication:'authenticated'}];
    await page.locator('#refresh').click();
    await page.getByText('目前無法使用',{exact:true}).waitFor();
    const after = await colors();
    assert.equal(after[1], before[0], 'a refreshed sign-in becomes confirmed');
    assert.notEqual(after[0], before[0]);
    assert.equal((await states.allTextContents())[2], '狀態待確認');
    assert.notEqual(after[2], before[0]);
    await page.setViewportSize({width:320,height:750});
    assert(await states.evaluateAll(els => els.every(el => el.getBoundingClientRect().right <= innerWidth)));
  } finally { await page.unroute(route); }
};

// Use disposable ttyd only. Clipboard permissions are granted for this test origin.
exports.terminal = async (page, go) => {
  await page.setViewportSize({width:1440,height:880});
  // The server restarts the shell on exit. Close the real browser socket once instead.
  await page.addInitScript(() => {
    const Socket = window.WebSocket;
    window.WebSocket = class extends Socket {
      constructor(...args) {
        super(...args);
        if (new URL(this.url).pathname.endsWith('/ws')) {
          window.closeTestTerminal = () => this.close(1000);
          window.WebSocket = Socket;
        }
      }
    };
  });
  let opened = 0, closed = 0;
  page.on('websocket', ws => {
    if (new URL(ws.url()).pathname.endsWith('/ws')) {
      opened++;
      ws.on('close', () => closed++);
    }
  });
  await go('terminal');
  await page.waitForFunction(() => window.term?.buffer?.active.cursorY > 0);
  const toolbar = page.getByRole('region', {name:'終端機工具列'});
  const button = name => toolbar.getByRole('button', {name, exact:true});
  const input = page.locator('.xterm-helper-textarea');
  const send = async data => {
    await input.focus();
    await page.keyboard.type(data);
    await page.keyboard.press('Enter');
  };
  const visible = mark => page.waitForFunction(text => {
    const term = window.term;
    if (!term?.buffer) return false;
    const b = term.buffer.active;
    return Array.from({length:term.rows}, (_, i) => b.getLine(b.viewportY+i)?.translateToString(true)).includes(text);
  }, mark);
  await send('printf "TOOL-%s\\n" READY');
  await visible('TOOL-READY');
  await toolbar.getByText('已連線',{exact:true}).waitFor({timeout:2500});
  await button('複製畫面').click();
  assert((await page.evaluate(() => navigator.clipboard.readText())).includes('TOOL-READY'));
  await page.evaluate(() => {
    const t = window.term,b = t.buffer.active;
    for (let i = 0; i < b.length; i++) {
      if (b.getLine(i).translateToString(true) === 'TOOL-READY') return t.select(5,i,5);
    }
    throw new Error('missing output');
  });
  await button('複製選取').click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()),'READY');
  await button('全螢幕').click();
  await page.waitForFunction(() => document.fullscreenElement);
  await button('退出全螢幕').click();
  await page.waitForFunction(() => !document.fullscreenElement);
  await button('清除畫面').click();
  await page.waitForFunction(() => window.term.buffer.active.length === window.term.rows &&
    window.term.buffer.active.getLine(0).translateToString(true).indexOf('TOOL-READY') < 0);
  await send('printf "AFTER-%s\\n" CLEAR');
  await visible('AFTER-CLEAR');
  for (const width of [801,800,390,320]) {
    await page.setViewportSize({width,height:720});
    await page.waitForTimeout(100);
    const box = await toolbar.boundingBox(), screen = await page.locator('.xterm-screen').boundingBox();
    assert(box.x >= 0 && box.x+box.width <= width && box.y+box.height <= screen.y + 1);
    assert(screen.x+screen.width <= width+1 && screen.y+screen.height <= 721);
    for (const name of ['複製畫面','清除畫面','全螢幕']) {
      const b = await button(name).boundingBox();
      assert(b.x >= 0 && b.x+b.width <= width && b.height >= 40);
    }
  }
  assert.equal(opened,1);
  assert.equal(closed,0);
  await page.evaluate(() => window.closeTestTerminal());
  await toolbar.getByText('已中斷',{exact:true}).waitFor();
  await input.focus();
  await page.keyboard.press('Enter');
  await toolbar.getByText('已連線',{exact:true}).waitFor();
  assert.equal(opened,2);
};

exports.restricted = async (page, go) => {
  // An embedded console may lack both clipboard and document fullscreen.
  await page.setViewportSize({width:320,height:680});
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', {value:undefined});
    Element.prototype.requestFullscreen = async () => { throw new Error('restricted'); };
  });
  await go('terminal');
  await page.waitForFunction(() => innerWidth === 320 && matchMedia('(max-width: 800px)').matches);
  const bar = page.getByRole('region',{name:'終端機工具列'});
  await bar.getByText('已連線',{exact:true}).waitFor();
  await bar.getByRole('button',{name:'複製畫面'}).click();
  await bar.getByText('無法複製，請允許剪貼簿存取').waitFor();
  await bar.getByRole('button',{name:'全螢幕'}).click();
  await bar.getByRole('button',{name:'退出全螢幕'}).waitFor();
  assert(!await page.locator('#od-plugin-menu').isVisible());
  await page.keyboard.press('Escape');
  await page.locator('#od-plugin-menu').waitFor();
  assert(!await bar.getByText('Terminal',{exact:true}).isVisible(), 'do not duplicate the mobile page title');
  const right = await bar.getByRole('button',{name:'全螢幕'}).boundingBox();
  assert(right.x+right.width <= 310, 'leave 10px on the right');
};

// Explicitly opt in with credentials for a disposable, loopback-only QA instance.
// The test writes a short marker in the browser clipboard and runs printf in ttyd.
if (require.main === module) {
  (async () => {
    const {chromium} = require('playwright');
    const {OD_QA_ORIGIN: origin, OD_QA_USER: username, OD_QA_PASSWORD: password} = process.env;
    assert(/^http:\/\/127\.0\.0\.1:\d+$/.test(origin) && username && password, 'Provide isolated OD_QA_* variables');
    const browser = await chromium.launch();
    try {
      const paths = {mcp:'/mcp-admin/', paseo:'/paseo/setup/', terminal:'/console/', omnigent:'/settings/omnigent'};
      const targets = {mcp:'#app .shell main', paseo:'#service-title', terminal:'.xterm-screen',
        omnigent:'[data-testid="omnigent-integration-section"] select'};
      for (const [name,test] of Object.entries(module.exports)) {
        const ctx = await browser.newContext({
          httpCredentials:{origin,username,password}, locale:'zh-TW',
          isMobile:name === 'restricted', hasTouch:name === 'restricted',
        });
        try {
          await ctx.grantPermissions(['clipboard-read','clipboard-write'], {origin});
          await ctx.addInitScript(() => {
            localStorage.setItem('open-design:locale','zh-TW');
            localStorage.setItem('open-design:locale-source','manual');
          });
          const page = await ctx.newPage();
          const go = async id => {
            await page.goto(origin + paths[id], {waitUntil:'domcontentloaded'});
            await page.locator(targets[id]).first().waitFor();
            await page.locator('#od-plugin-nav').waitFor({state:'attached'});
            if (id === 'paseo') await page.waitForFunction(() => document.querySelector('#observed')?.textContent.includes(':'));
          };
          await test(page, go);
          console.log(name, 'PASS');
        } finally { await ctx.close(); }
      }
    } finally { await browser.close(); }
  })().catch(error => { console.error(error); process.exitCode = 1; });
}
