// Jars, offer, bag and bulk wholesale on mombasafish.com/honey (offline). Database rules: migration honey_03_jars_offer_bag.
const path=require('path'),fs=require('fs'),http=require('http');const {chromium}=require(process.env.PLAYWRIGHT||'playwright');
const SITE=path.resolve(process.env.SITE||path.join(__dirname,'..','..','mombasafish'));let bad=0;
const ok=(c,n,x)=>{if(!c)bad++;console.log((c?'ok ':'FAIL ')+n+(c||x===undefined?'':' '+JSON.stringify(x)))};
const Z=(a,b,c,d,e)=>[{size_g:300,price_kes:a,normal_kes:null,is_new:true},{size_g:500,price_kes:b,normal_kes:c},{size_g:1000,price_kes:d,normal_kes:e}];
const P=(slug,name,sw,r,w,sizes,g)=>({slug,name,swahili_name:sw,description:'d',image_url:null,retail_kes_per_kg:r,wholesale_kes_per_kg:w,min_qty_kg:.25,step_kg:.25,pricing_group:g||'extracted_honey',wholesale_min_kg:7,sizes});
const CAT={wholesale_min_kg:7,bag_kes:50,offer:{name:'New harvest offer',until:'2027-01-31'},groups:[{code:'extracted_honey',label:'Extracted honey',wholesale_min_kg:7},{code:'honeycomb',label:'Natural honeycomb',wholesale_min_kg:7}],
 products:[P('mangrove','Mangrove Honey','Asali ya Mikoko',1800,1200,Z(500,800,900,1500,1800)),P('wild-forest','Wild Forest Honey','Asali ya Msituni',1600,1000,Z(500,800,null,1500,1600)),P('honeycomb','Natural Honeycomb','Sega la Asali',2200,1500,[],'honeycomb')]};
(async()=>{const s=http.createServer((q,r)=>{const f=path.join(SITE,decodeURIComponent(q.url.split('?')[0]));if(!fs.existsSync(f)||fs.statSync(f).isDirectory()){r.writeHead(404);return r.end()}r.writeHead(200,{'content-type':f.endsWith('.html')?'text/html':f.endsWith('.css')?'text/css':f.endsWith('.js')?'text/javascript':'image/jpeg'});r.end(fs.readFileSync(f))}).listen(0);
const base='http://127.0.0.1:'+s.address().port,b=await chromium.launch({executablePath:'/usr/bin/google-chrome',args:['--no-sandbox']});
const c=await b.newContext({viewport:{width:390,height:844},isMobile:true,hasTouch:true});let sent=null;const errs=[];
await c.route(/googleapis|cloudflare|googletag/,r=>r.abort());
await c.route('https://tcpqbrchpxpshmqprbkv.supabase.co/**',r=>{const u=r.request().url(),H={'access-control-allow-origin':'*','access-control-allow-headers':'*'};if(r.request().method()==='OPTIONS')return r.fulfill({status:200,headers:H});
 const j=o=>r.fulfill({status:200,contentType:'application/json',headers:H,body:JSON.stringify(o)});if(u.includes('catalogue'))return j(CAT);if(u.includes('place_order')){sent=r.request().postDataJSON().p;return j({order_number:'NRB-DEC 300',tracking_code:'ABCD',total_kg:9,subtotal_kes:11600,groups:{}})}return j({})});
const p=await c.newPage();p.on('pageerror',e=>errs.push(e.message));await p.goto(base+'/honey.html');await p.waitForSelector('#card-mangrove [data-jar]');
const t=async q=>(await p.textContent(q)).replace(/\s+/g,' ');const plus=(sl,g)=>p.click(`#card-${sl} [data-jar="${g}"] [data-j="1"]`);
const m=await t('#card-mangrove');ok(m.includes('KES 1,500KES 1,800')&&m.includes('KES 800KES 900')&&m.includes('300 g jarNewKES 500'),'offer and normal prices',m);
ok((await t('#offer')).includes('31 January 2027'),'offer end date');ok(!(await t('#card-wild-forest [data-jar="500"]')).includes('900'),'no made-up discount on wild forest 500 g');
await plus('mangrove',500);await plus('mangrove',500);await plus('wild-forest',1000);ok((await t('#stTotal'))==='KES 3,100','jars add up',await t('#stTotal'));ok(await p.isVisible('#details'),'form opens');
await p.screenshot({path:'/tmp/h1.png'});
await p.click('#card-mangrove summary');await p.fill('#q-mangrove','3');await p.dispatchEvent('#q-mangrove','change');ok(!(await p.isVisible('#details'))&&(await t('#sumBody')).includes('Add 4 kg more'),'3 kg wholesale is not accepted',await t('#sumBody'));
await p.click('#card-mangrove [data-set="7"]');ok((await t('#stTotal'))==='KES 11,500'&&await p.isVisible('#details'),'7 kg wholesale 8,400',await t('#stTotal'));
await p.click('[data-bag="1"]');await p.click('[data-bag="1"]');ok((await t('#stTotal'))==='KES 11,600','two bags',await t('#stTotal'));
await p.locator('#summary').scrollIntoViewIfNeeded();await p.screenshot({path:'/tmp/h2.png'});
await p.fill('#fName','Trial Buyer');await p.fill('#fPhone','0799000111');await p.selectOption('#fCounty','Nairobi');await p.fill('#fTown','Westlands');await p.fill('#fAddr','Road 1');await p.click('#btnReview');
ok((await t('#revLines')).includes('Mangrove Honey 500 g jar')&&(await t('#revLines')).includes('Carrier bag'),'review');await p.check('#fConfirm');await p.click('#btnPlace');await p.waitForSelector('#done:not([hidden])');
ok(sent.bags===2&&JSON.stringify(sent.lines)===JSON.stringify([{slug:'mangrove',size_g:500,jars:2},{slug:'mangrove',kg:7,bulk:true},{slug:'wild-forest',size_g:1000,jars:1}]),'sent',sent);ok(!(await t('#doneSum')).includes('prices changed'),'total matches the database');
ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'no sideways scroll');
for(const [u,sel] of [['/catalogue.html','[data-name*="500g jar"][data-honey-offer]'],['/fish/asali-ya-mikoko.html','.padd']]){await p.goto(base+u);ok(await p.getAttribute(sel,'data-price')==='800',u+' 800 now');const q=await c.newPage();await q.addInitScript(()=>{const D=Date.parse('2027-02-02');Date.now=()=>D});await q.goto(base+u);ok(await q.getAttribute(sel,'data-price')==='900'&&!(await q.textContent('body')).includes('KES 800 / '+(u[1]==='c'?'jar':'pc')),u+' 900 after the offer');await q.close()}
ok(!errs.length,'no page errors',errs);console.log(bad?bad+' FAILED':'ALL PASS');await b.close();s.close()})().catch(e=>{console.error(e);process.exit(1)});
