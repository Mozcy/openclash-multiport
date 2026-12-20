// LuCI 6750c32 groups every [data-tab] by parent, including OpenClash buttons.
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const {parseHTML} = require('linkedom');
const read = name => fs.readFileSync(path.join(__dirname, '..', name), 'utf8');
const {document} = parseHTML(`<html><body>
  <div id="sub-struct-tabs" class="oc-tpl-tabs">
    <button class="oc-tpl-tab active" data-tab="groups">结构</button>
    <button class="oc-tpl-tab" data-tab="rules">规则</button>
  </div>
  <div id="tpl-tabs" class="oc-tpl-tabs">
    <button class="oc-tpl-tab active" data-tab="groups">结构</button>
    <button class="oc-tpl-tab" data-tab="rules">规则</button>
    <button class="oc-tpl-tab" data-tab="extra">其他</button>
  </div>
  <div id="native"><div data-tab="general" data-tab-title="常规"><input></div></div>
</body></html>`);

// Model the first visit without a saved tab. A text-only button has no element child.
function initTabs() {
  const parents = new Set([...document.querySelectorAll('[data-tab]')].map(el => el.parentNode));
  for (const parent of parents) {
    if (parent.getAttribute('data-initialized') === 'true') continue;
    const panes = [...parent.children];
    const menu = panes.map(() => document.createElement('li'));
    const index = panes.findIndex(pane => pane.firstElementChild);
    menu[index].classList.add('cbi-tab');
    panes[index].setAttribute('data-tab-active', 'true');
  }
}

assert.throws(initTabs, /classList/);
assert.match(read('status.htm'), /<script defer src="[^"]*oc-proxy-multiport\.js/);
vm.runInNewContext(read('oc-proxy-multiport.js'), {document});
initTabs();
assert.equal(document.querySelector('#native > div').getAttribute('data-tab-active'), 'true');
assert.deepEqual([...document.querySelectorAll('.oc-tpl-tab')].map(el => el.dataset.tab),
  ['groups', 'rules', 'groups', 'rules', 'extra']);
assert.equal(document.querySelectorAll('.oc-tpl-tab[data-tab-active]').length, 0);
console.log('PASS: OpenClash preview controls retain data-tab and LuCI initializes native panes');
