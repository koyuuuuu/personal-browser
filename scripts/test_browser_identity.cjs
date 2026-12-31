// Run the app's boolean detector offline. Never load a live player or account.
const {chromium} = require('playwright');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const script = fs.readFileSync('App/BrowserIdentity.swift','utf8')
    .split('static let warningScript = #"""')[1].split('"""#')[0];
const warning = 'このブラウザはサポートされていません。<br>SafariまたはGoogle Chromeを使ってこのページを開いてください。';

(async()=>{
  const browser = await chromium.launch({executablePath:'/usr/bin/chromium',headless:true,args:['--no-sandbox']});
  try {
    const page = await browser.newPage();
    await page.route('**/*',r=>r.abort());
    for (const [html,expected] of [
      [warning,true],
      ['<nav>home</nav><div role="alert">'+warning+'</div>',true],
      ['<main>Your browser is not supported. Please use Safari or Chrome.</main>',true],
      ['<h1>Unsupported browser</h1>Try opening this page in Chrome.',true],
      ['<p style="opacity:0">'+warning+'</p>',false],
      ['<div hidden>'+warning+'</div>',false],
      ['<p>Safari またはChromeをご利用ください。</p>',false],
      ['<p>このブラウザはサポートされていません。</p>',false],
      ['<p>再生エラー。このブラウザはサポートされていません。Chromeをお試しください。</p>',false],
      ['<article>'+warning+'</article>',false],
      ['<main><blockquote>'+warning+'</blockquote></main>',false],
      ['<input type=password>'+warning,false],
      ['<iframe srcdoc="'+warning+'"></iframe>',false],
      ['<div contenteditable="true"></div>'+warning,false],
      ['<aside style="opacity:0" role="alert">'+warning+'</aside>',false],
    ]) {
      await page.setContent(html);
      assert.equal(await page.evaluate(script),expected,html);
    }
    await page.setContent('<video></video>'+warning);
    await page.evaluate(()=>Object.defineProperty(document.querySelector('video'),'paused',{value:false}));
    assert.equal(await page.evaluate(script),false);
    console.log('Browser warning fixtures passed.');
  } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1;});
