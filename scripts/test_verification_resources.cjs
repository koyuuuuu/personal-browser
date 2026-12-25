// Offline fixtures only. No request reaches a real verification provider.
const {chromium} = require('playwright');
const fs = require('node:fs');
const assert = require('node:assert/strict');
function source(file, name) {
  return fs.readFileSync('App/'+file+'.swift','utf8').split('static let '+name+' = ')[1]
    .split('"""')[1].trim();
}
const rules = JSON.parse('['+source('ContentBlocking','exceptions')+']');
function allowed(url, party='third-party', type='script') {
  return rules.some(({trigger:t,action})=>action.type==='ignore-previous-rules' &&
    new RegExp(t['url-filter']).test(url) &&
    (!t['load-type'] || t['load-type'].includes(party)) &&
    (!t['resource-type'] || t['resource-type'].includes(type)));
}
const origin = 'https://challenges.cloudflare.com';
const config = 'https://shop.test/api/user/turnstile-config';
assert(allowed(origin+'/turnstile/v0/api.js'));
assert(allowed(origin+'/cdn-cgi/challenge-platform/widget','third-party','document'));
assert(allowed('https://shop.test/cdn-cgi/challenge-platform/resource','first-party'));
assert(allowed(config,'first-party','raw'));
assert(!allowed(config,'third-party','raw'));
assert(!allowed(config,'first-party','image'));
assert(!allowed(origin+'.test/turnstile/v0/api.js'));
assert(!allowed('https://shop.test/cdn-cgi/beacon/','first-party'));
assert(!allowed('https://ads.test/script.js?url='+origin+'/turnstile/v0/api.js'));

(async()=>{
  const browser=await chromium.launch({executablePath:'/usr/bin/chromium',headless:true,args:['--no-sandbox']});
  try {
    const page=await browser.newPage();
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    const prefix=source('BrowserTab','prefix');
    const scripts=[source('BrowserTab','mediaScript'),source('QuietFullscreenController','script'),
      source('BackgroundAudioScript','pauseIntent')];
    await page.addInitScript(`
      window.before = [Element.prototype.requestFullscreen,HTMLMediaElement.prototype.pause];
      window.mediaReports = 0;
      window.webkit = {messageHandlers:{
        personalBrowserMedia:{postMessage(){mediaReports++}},
        browserQuietFullscreen:{postMessage(){}}
      }};
      ${scripts.map(s=>prefix+'\n'+s+'\n}').join('\n')}
    `);
    const excluded=[origin+'/widget','https://shop.test/cdn-cgi/challenge-platform/widget',
      'https://account.nicovideo.jp/spa/login/index.html'];
    const urls=[...excluded,origin+'.test/player','https://shop.test/player','https://ch.nicovideo.jp/player'];
    await page.route('**/*',route=>route.fulfill({contentType:'text/html',
      body:route.request().url()==='https://shop.test/' ?
        urls.map(url=>'<iframe src="'+url+'"></iframe>').join('') : '<p>widget</p>'}));
    await page.goto('https://shop.test/');
    for (const url of urls) {
      const frame=page.frame({url});
      const state=await frame.evaluate(()=>[before[0]!==Element.prototype.requestFullscreen,
        before[1]!==HTMLMediaElement.prototype.pause,mediaReports>0]);
      assert.deepEqual(state,Array(3).fill(!excluded.includes(url)),url);
    }
    await page.goto('https://account.nicovideo.jp/spa/login/index.html');
    assert.equal(await page.evaluate(()=>before[0]===Element.prototype.requestFullscreen &&
      before[1]===HTMLMediaElement.prototype.pause && mediaReports===0),true);
    await page.goto('https://ch.nicovideo.jp/player');
    assert.equal(await page.evaluate(()=>before[0]!==Element.prototype.requestFullscreen &&
      before[1]!==HTMLMediaElement.prototype.pause && mediaReports>0),true);
    assert.deepEqual(errors,[]);
    console.log('Verification resource scope and media script isolation passed in local fixtures.');
  } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1;});
