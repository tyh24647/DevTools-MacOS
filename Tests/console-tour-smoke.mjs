import {chromium} from 'playwright';
import fs from 'node:fs/promises';
import http from 'node:http';
import assert from 'node:assert/strict';
const project = new URL('../',import.meta.url);
const read = file => fs.readFile(new URL(file,project),'utf8');
const server = http.createServer((req,res) => res.end('<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head><body><button id="before">Page button</button><main style="height:2000px">Tour test page</main></body></html>'));
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin = `http://127.0.0.1:${server.address().port}`;
const browser = await chromium.launch({executablePath:process.env.DEVTOOLS_BROWSER_PATH,headless:true,args:['--no-sandbox']});
let checks = 0;
try {
 for (const source of ['SafariExtension/Resources/page-runtime.js','BrowserResources/page-runtime.js']) {
  const page = await browser.newPage({viewport:{width:390,height:844},reducedMotion:'reduce'});
  await page.goto(origin);
  await page.evaluate(()=>{globalThis.__DTExpectedURL=location.href;});
  await page.addScriptTag({content:await read('SafariExtension/Resources/vendor/eruda.js')});
  await page.evaluate(()=>{globalThis.completedCalls=0;globalThis.devtoolsMedia={postMessage:async()=>{completedCalls++;return true;}};});
  for (const file of ['BrowserResources/console-tour.js',source]) await page.addScriptTag({content:await read(file)});
  await page.evaluate(()=>__DevToolsRuntime.apply({pro:false,console:{}},{run:false},''));
  assert.equal(await page.locator('[data-devtools-console-tour]').count(),0); checks++;
  await page.locator('#before').focus();
  await page.evaluate(()=>__DevToolsRuntime.apply({pro:false,console:{}},{run:true},''));
  const host=page.locator('[data-devtools-console-tour]');
  await host.waitFor({state:'visible'});
  assert.equal(await host.getByRole('dialog',{name:'Your console is right here'}).count(),1);checks++;
  await page.screenshot({path:'/tmp/DevTools-console-tour-portrait.png'});
  await page.setViewportSize({width:844,height:390});
  await page.waitForTimeout(60);
  const box=await host.locator('.card').boundingBox();
  assert.ok(box.x>=0 && box.y>=0 && box.x+box.width<=844 && box.y+box.height<=390);checks++;
  await host.getByRole('button',{name:'Open DevTools console',exact:true}).click();
  assert.equal(await host.getByRole('heading',{name:'Explore the page'}).count(),1);checks++;
  assert.equal(await page.evaluate(()=>__DTAssets.eruda.get()._isShow),true);checks++;
  await page.waitForTimeout(400);
  assert.equal(await page.evaluate(()=>getComputedStyle(__DTAssets.eruda.get()._$el.get(0)).display !== "none"),true);checks++;
  await page.screenshot({path:'/tmp/DevTools-console-tour-step2.png'});
  await host.getByRole('button',{name:'Got it',exact:true}).click();
  assert.equal(await host.count(),0);checks++;
  assert.equal(await page.evaluate(()=>completedCalls),1);checks++;
  await page.evaluate(()=>__DevToolsRuntime.apply({pro:false,console:{}},{run:true},''));
  assert.equal(await host.count(),0);checks++;
  if (source.startsWith('SafariExtension/')) {
   await page.evaluate(() => {
    const video = document.createElement('video');
    video.src = '/sample.mp4';
    video.width = 320;
    video.height = 180;
    document.body.prepend(video);
   });
   await page.addScriptTag({content:await read('BrowserResources/media-resources.js')});
   const videoTour = page.locator('[data-devtools-video-tour]');
   await page.evaluate(() => __DTMedia.setEnabled(true, false));
   assert.equal(await videoTour.count(), 0); checks++;
   await page.evaluate(() => __DTMedia.setEnabled(true, true));
   await videoTour.getByRole('heading', {name:'Save video from Safari'}).waitFor();
   await videoTour.getByRole('button', {name:'Next',exact:true}).click();
   assert.equal(await videoTour.getByRole('heading', {name:'Record, save, and open'}).count(), 1); checks++;
   await videoTour.getByRole('button', {name:'Got it',exact:true}).click();
   await page.evaluate(() => __DTMedia.refresh());
   assert.equal(await videoTour.count(), 0); checks++;
   assert.equal(await page.evaluate(() => localStorage.getItem('devtools.video-download-tour-v1')), 'done'); checks++;
  }
  // New document: native completion suppresses the tour independently of origin storage.
  await page.reload();
  await page.evaluate(()=>{globalThis.__DTExpectedURL=location.href;});
  await page.addScriptTag({content:await read('SafariExtension/Resources/vendor/eruda.js')});
  await page.evaluate(()=>{localStorage.removeItem('devtools.console-tour-v1');});
  for(const file of ['BrowserResources/console-tour.js',source]) await page.addScriptTag({content:await read(file)});
  await page.evaluate(()=>__DevToolsRuntime.apply({pro:false,console:{},consoleTourCompleted:true},{run:true},''));
  assert.equal(await host.count(),0);checks++;
  await page.evaluate(()=>__DevToolsRuntime.apply({pro:false,console:{}},{run:true},''));
  await host.waitFor({state:'visible'});
  await page.screenshot({path:'/tmp/DevTools-console-tour-step1.png'});
  await page.keyboard.press('Escape');
  assert.equal(await host.count(),0);checks++;
  assert.equal(await page.evaluate(()=>localStorage.getItem('devtools.console-tour-v1')),'done');checks++;
  await page.close();
 }
 console.log(`Passed ${checks} tour checks across Safari and in-app runtimes.`);
} finally { await browser.close(); server.close(); }
