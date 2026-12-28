import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
const source = readFileSync(new URL('../content.js',import.meta.url),'utf8');
const plain = value => JSON.parse(JSON.stringify(value));
const VIDEO = 'dQw4w9WgXcQ';
// content.js on a watch page without a real player: metadata comes from NPAdapters, page and app messages by hand.
function harness() {
  const sent = [], toMain = [], timers = [], handlers = {};
  let now = 1000, onApp, id = VIDEO;
  const window = {addEventListener:(type,fn)=>{handlers[type]=fn;}, postMessage:m=>toMain.push(plain(m))};
  const context = vm.createContext({window, console, Map, URL, Date:{now:()=>now}, location:{hostname:'www.youtube.com',origin:'https://www.youtube.com'},
    document:{querySelector:()=>null,querySelectorAll:()=>[],addEventListener(){}},
    MutationObserver:class{observe(){}disconnect(){}}, setTimeout:fn=>{timers.push(fn);return timers.length;}, setInterval:()=>1, clearInterval(){},
    NPAdapters:{readYT:()=>({site:'yt',videoId:id,title:'T',artist:'A',duration:100,artwork:[],isAd:false})},
    chrome:{runtime:{id:'ext',sendMessage:async m=>{sent.push(plain(m.message));},onMessage:{addListener:fn=>{onApp=fn;}}}}});
  vm.runInContext(source,context);
  const run = () => { while (timers.length) timers.shift()(); };
  run();
  return {sent, toMain, advance:ms=>{now+=ms;}, navigate:v=>{id=v;handlers.popstate();run();},
    app:m=>onApp(m,{id:'ext'},()=>{}),
    page:(lang,video=VIDEO)=>handlers.message({source:window,origin:'https://www.youtube.com',data:{channel:'subline-v1',direction:'from-main',kind:'captions',videoId:video,lang,trackKind:'manual',cues:[{s:1,e:2,text:lang}]}}),
    lines:()=>sent.filter(m=>m.type==='cues'&&m.cues.length).map(m=>(m.slot??1)+':'+m.trackId)};
}
test('a second track turned off while the player still fetches it does not become the main text',()=>{
  const h=harness(); h.page('en');
  h.app({type:'selectCaptions',trackId:'ko',slot:2}); h.app({type:'selectCaptions',trackId:'',slot:2});
  h.page('ko'); h.page('ko'); // the bridge may post the same track twice
  assert.deepEqual(h.lines(),['1:en']);
});
test('a second track replaced while on its way does not become the main text',()=>{
  const h=harness(); h.page('en');
  h.app({type:'selectCaptions',trackId:'ko',slot:2}); h.app({type:'selectCaptions',trackId:'ja',slot:2});
  h.page('ko'); h.page('ja');
  assert.deepEqual(h.lines(),['1:en','2:ja']);
});
test('a former second track is still accepted when chosen again, later from the player, or on another video',()=>{
  const off=h=>{h.page('en');h.app({type:'selectCaptions',trackId:'ko',slot:2});h.app({type:'selectCaptions',trackId:'',slot:2});};
  let h=harness(); off(h); h.app({type:'selectCaptions',trackId:'ko',slot:1}); h.page('ko');
  assert.deepEqual(h.lines(),['1:en','1:ko']);
  h=harness(); off(h); h.app({type:'selectCaptions',trackId:'ko',slot:2}); h.page('ko');
  assert.deepEqual(h.lines(),['1:en','2:ko']);
  h=harness(); off(h); h.advance(15001); h.page('ko');
  assert.deepEqual(h.lines(),['1:en','1:ko']);
  h=harness(); off(h); h.navigate('aaaaaaaaaaa'); h.page('ko','aaaaaaaaaaa');
  assert.deepEqual(h.lines(),['1:en','1:ko']);
});
