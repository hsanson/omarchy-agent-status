const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(`${__dirname}/../HerdrState.js`, 'utf8').replace(/^\.pragma library\s*/, '');
const herdr = vm.createContext({});
vm.runInContext(source, herdr);

const machines = [{ name: 'zephyrus', state: 'connected', temporary: false }, { name: 'draft', state: 'connected', temporary: true }];
const terminal = (address, word, more = {}) => ({
  address, state: 'live', reported: true, name: '<img src="https://example.invalid/tracker">',
  status: { state: word, app: 'omp' }, ...more
});
const event = (seq, type, address, data) => ({ method: 'event', params: { seq, type, terminal: address, data } });
const ids = (state, hosts = machines) => herdr.visible(state, hosts).map(a => a.id);

let state = herdr.step(herdr.empty(), { seq: 10, terminals: [
  terminal('t1', 'idle'), terminal('zephyrus/t2', 'working'), terminal('draft/t3', 'working'),
  terminal('t4', 'working', { reported: false }), terminal('t5', 'done', { state: 'finished' })
]}, machines);
assert.deepEqual(Array.from(ids(state)), ['t1', 'zephyrus/t2']);
assert.equal(state.notify, '');
assert.equal(herdr.visible(state, machines)[0].name, '<img src="https://example.invalid/tracker">');

state = herdr.step(state, event(11, 'status', 'zephyrus/t2', { status: { state: 'blocked' }, reported: true }), machines);
assert.equal(state.notify, 'attention');
assert.equal(herdr.visible(state, machines)[1].status, 'attention');
state = herdr.step(state, event(12, 'status', 'zephyrus/t2', { status: { state: 'error' }, reported: true }), machines);
assert.equal(state.notify, '');
state = herdr.step(state, event(13, 'status', 'zephyrus/t2', { status: { state: 'done' }, reported: true }), machines);
assert.equal(state.notify, 'completed');
state = herdr.step(state, event(13, 'status', 'zephyrus/t2', { status: { state: 'blocked' } }), machines);
assert.equal(state.notify, 'completed'); // replay ignored
state = herdr.step(state, event(14, 'finished', 'zephyrus/t2', { reason: 'exited' }), machines);
assert.deepEqual(Array.from(ids(state)), ['t1']);

const down = [{ name: 'zephyrus', state: 'needs_login', temporary: false }];
assert.deepEqual(Array.from(ids(herdr.step(state, { method: 'missed', params: { seq: 30, terminals: [terminal('zephyrus/t2', 'blocked')] } }, down), down)), []);
assert.equal(herdr.unavailable(down, true)[0].state, 'needs login');
state = herdr.step(state, { method: 'missed', params: { seq: 31, terminals: [terminal('zephyrus/t2', 'done')] } }, machines);
assert.equal(state.notify, ''); // remote reconnect must not replay completion
assert.deepEqual(Array.from(ids(state)), ['zephyrus/t2']);
assert.equal(herdr.step(state, event(32, 'created', 'zephyrus/t4', terminal('zephyrus/t4', 'blocked')), machines).notify, '');
assert.equal(herdr.step(state, event(33, 'status', 'zephyrus/t2', { status: { state: 'working' } }), down).notify, '');
let offline = herdr.step(state, { method: 'missed', params: { seq: 34, terminals: [terminal('zephyrus/t9', 'working')] } }, down);
offline = herdr.step(offline, event(35, 'status', 'zephyrus/t9', { status: { state: 'blocked' } }), down);
assert.equal(offline.notify, '');
assert.deepEqual(Array.from(ids(offline, down)), []);
let local = herdr.step(offline, { method: 'missed', params: { seq: 36, terminals: [terminal('t8', 'working'), terminal('t9', 'waiting')] } }, machines);
assert.equal(herdr.visible(local, machines)[1].status, 'unknown');
local = herdr.step(local, event(37, 'status', 't8', { status: { state: 'error' } }), machines);
assert.equal(local.notify, 'attention');
console.log('Herdr state: snapshots, transitions, reconnect, remote loss, finished, and unreported terminals passed');
