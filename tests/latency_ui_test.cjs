// Dev-only dependency: npm install --prefix tests --no-save linkedom
// Run from the repository root: node tests/latency_ui_test.cjs
const fs = require('fs'), path = require('path'), vm = require('vm'), assert = require('assert');
const {parseHTML} = require('linkedom');
const root = path.resolve(__dirname, '..');
const script = fs.readFileSync(path.join(root, 'oc-proxy-multiport.js'), 'utf8');
const tick = () => new Promise(resolve => setImmediate(resolve));

async function boot(options = {}) {
  const {document, window} = parseHTML(fs.readFileSync(path.join(root, 'status.htm'), 'utf8'));
  const $ = id => document.getElementById('oc-mp-' + id);
  const make = n => ({id:'mp_' + n, label:'fixture', host:'192.0.2.1', port:17893 + n,
    node:'Node ' + n, username:'Fixture', password:'FixtureSecret', enabled:n !== 7, applied:true});
  let remote = {ok:true, revision:1, entries:Array.from({length:7}, (_, i) => make(i + 1))};
  if (options.failover) {
    remote.entries[0].failover = 'fg_first';
    remote.selected = {mp_1:'Node 1'};
    remote.groups = [{id:'fg_first',name:'Shared',nodes:['Backup']}];
  }
  const timers = [];
  window.setTimeout = fn => timers.push(fn);
  window.clearTimeout = () => { timers.length = 0; };
  const snapshot = {ok:true,revision:1,ports:{},health:{}};
  const pending = [], calls = [], observers = [];
  let active = 0, maxActive = 0;
  document.getElementById('_mix_proxy').textContent = '192.0.2.1:7893';
  window.location = {hostname:'192.0.2.1'};
  window.confirm = () => true;
  for (const id of ['manager','node-dialog','group-dialog']) {
    $(id).showModal = function () { this.open = true; };
    $(id).close = function () { this.open = false; this.dispatchEvent(new window.Event('close')); };
  }
  for (const id of ['interval','timeout','failures','recoveries','idle','sample']) $(id).reportValidity = () => true;
  $('dialog').showModal = function () { this.open = true; };
  $('dialog').close = function () { this.open = false; };
  for (const id of ['host', 'port', 'node', 'username', 'password']) $(id).reportValidity = () => true;
  const response = data => ({ok:data.ok !== false, status:data.ok === false ? 409 : 200, json:async () => data});
  const context = vm.createContext({document, window, navigator:{}, StateManager:{current_status:{clash:true}},
    MutationObserver:options.liveMutations ? window.MutationObserver : class {constructor(fn) { observers.push(fn); } observe() {}},
    fetch:async (url, options) => {
      if (url.endsWith('/runtime')) return response(structuredClone(snapshot));
      if (url.endsWith('/nodes')) return response({ok:true,config:'test.yaml',nodes:['Backup','Other'].map(
        name => ({name,type:'SS',server:null,ip:null,available:true,delay:20}))});
      if (url.endsWith('/state')) { calls.push({action:'state'}); return response(structuredClone(remote)); }
      const action = url.split('/').pop(), form = new URLSearchParams(options.body);
      const payload = JSON.parse(form.get('payload'));
      calls.push({action, ...payload});
      assert(form.has('token') && options.method === 'POST');
      if (action === 'apply') {
        remote = {...remote, groups:payload.groups, settings:payload.settings, ok:true, revision:remote.revision + 1, entries:payload.entries.map(e => ({...e, applied:true}))};
        return response(structuredClone(remote));
      }
      assert.equal(action, 'delay', 'refresh must only request native node delay');
      assert(!('password' in payload) && !('port' in payload), 'no browser-supplied probe credentials/port');
      active++; maxActive = Math.max(maxActive, active);
      return new Promise(resolve => pending.push({action, id:payload.id, finish(override={}) {
        active--;
        const data = {delay:payload.id === 'default' ? 137 : 170, node:'Node', note:''};
        resolve(response({ok:true, id:payload.id, revision:payload.revision, ...data, ...override}));
      }}));
    }
  });
  vm.runInContext(script, context);
  vm.runInContext(script, context); // The page must not create a second scheduler.
  document.dispatchEvent(new window.Event('DOMContentLoaded'));
  await tick();
  const latency = index => $('rows').children[index].children[2];
  async function finish(action, id, override) {
    const index = pending.findIndex(p => (!action || p.action === action) && (!id || p.id === id));
    assert(index >= 0, 'missing request ' + action + '/' + id);
    pending.splice(index, 1)[0].finish(override); await tick();
  }
  async function finishAll() { while (pending.length) await finish(); }
  return {$, snapshot, timers, document, window, pending, calls, observers, latency, finish, finishAll,
    active:() => active, maxActive:() => maxActive};
}

module.exports = {boot, tick};
if (require.main === module) (async () => {
  const t = await boot();
  assert.equal(t.calls.filter(c => c.action === 'state').length, 1);
  assert.equal(t.active(), 5, 'five concurrent node probes');
  assert.equal(t.$('rows').querySelectorAll('.oc-mp-delay-spinner').length, 7);
  assert.equal(t.$('rows').children[0].children.length, 5, 'no added column');
  assert(t.$('rows').children[0].querySelector('[aria-label="编辑"]').disabled);
  assert(!t.$('rows').children[1].querySelector('[aria-label="编辑"]').disabled);
  await t.finish('delay', 'mp_1');
  assert.equal(t.latency(1).textContent, '170 ms');
  assert(!t.latency(1).querySelector('button').disabled, 'finished row can immediately refresh again');
  assert(!t.latency(1).querySelector('.oc-mp-delay-spinner'));
  assert(t.$('refresh').disabled, 'other nodes still pending');
  await t.finishAll();
  assert.equal(t.maxActive(), 5);
  assert(!t.calls.some(c => c.id === 'mp_7'), 'disabled entry never probed');
  assert(!t.$('refresh').disabled, 'batch finishes with last node, no follow-up request');
  assert.equal(t.$('refresh-label').textContent, '刷新延迟');
  t.observers.forEach(fn => fn()); await tick();
  assert.equal(t.pending.length, 0, 'status notification does not retest');

  for (const override of [{}, {delay:null, note:'timeout'}, {ok:false, error:'network error'},
                         {ok:false, conflict:true, error:'selection changed'}, {delay:'invalid'}]) {
    const before = t.calls.length;
    t.latency(2).querySelector('button').click(); await tick();
    assert(t.$('refresh').disabled);
    await t.finish('delay', 'mp_2', override);
    assert.equal(t.pending.length, 0, 'single refresh produces no hidden follow-up');
    assert.equal(t.calls.length - before, 1, 'exactly one request per row refresh');
    assert(!t.$('refresh').disabled, 'success/null/error all immediately release toolbar');
    assert.equal(t.$('refresh-label').textContent, '刷新延迟');
    assert(!t.latency(2).querySelector('button').disabled);
    assert(!t.latency(2).querySelector('.oc-mp-delay-spinner'));
    assert.equal(t.latency(2).textContent, Object.keys(override).length ? '-' : '170 ms');
  }

  const retained = t.latency(0).textContent;
  t.latency(1).querySelector('button').click(); await tick();
  const before = t.calls.length;
  t.$('rows').children[2].querySelector('[aria-label="编辑"]').click();
  t.$('node').value = 'Changed'; t.$('confirm').click(); await tick();
  assert.equal(t.latency(0).textContent, retained);
  assert(!t.latency(0).querySelector('.oc-mp-delay-spinner'));
  assert(t.latency(2).querySelector('.oc-mp-delay-spinner'));
  await t.finish('delay', 'mp_1', {delay:999});
  assert.equal(t.latency(1).textContent, '170 ms', 'stale reply cannot replace retained value');
  await t.finishAll();
  assert.deepEqual(t.calls.slice(before).filter(c => c.action === 'delay').map(c => c.id), ['mp_2']);
  assert(!t.$('refresh').disabled);
  t.document.getElementById('radio-mode').dispatchEvent(new t.window.Event('change'));
  assert.equal(t.latency(0).textContent, '-');
  assert.equal(t.latency(1).textContent, '170 ms');
  console.log('PASS: native-only refresh, immediate toolbar recovery for success/null/errors, five-way queue, apply isolation and stale responses');
})().catch(error => { console.error(error); process.exitCode = 1; });
