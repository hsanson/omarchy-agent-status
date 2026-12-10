.pragma library

function empty() {
  return { seq: -1, terminals: Object.create(null), ready: false, notify: "" }
}

function category(word) {
  if (word === "working") return "running"
  if (word === "blocked" || word === "error") return "attention"
  if (word === "done") return "completed"
  if (word === "idle") return "idle"
  return "unknown"
}

function machine(address) {
  var slash = address.indexOf("/")
  return slash < 0 ? "" : address.slice(0, slash)
}

function connected(address, machines) {
  var host = machine(address)
  if (!host) return true
  for (var i = 0; i < machines.length; i++) {
    if (machines[i].name === host) return machines[i].temporary !== true && machines[i].state === "connected"
  }
  return false
}

function snapshot(payload) {
  if (!payload || !Array.isArray(payload.terminals) || typeof payload.seq !== "number") return null
  var terminals = Object.create(null)
  for (var i = 0; i < payload.terminals.length; i++) {
    var terminal = payload.terminals[i]
    if (terminal && typeof terminal.address === "string" && terminal.address.length <= 256)
      terminals[terminal.address] = terminal
  }
  return { seq: payload.seq, terminals: terminals, ready: true, notify: "" }
}

function step(state, message, machines) {
  if (!message || typeof message !== "object") return state
  if (Array.isArray(message.terminals)) return snapshot(message) || state
  if (message.method === "missed") return snapshot(message.params) || state
  if (message.method !== "event" || !message.params) return state
  var event = message.params
  if (typeof event.seq !== "number" || event.seq <= state.seq) return state
  var address = event.terminal
  if (typeof address !== "string" || address.length > 256) return { seq: event.seq, terminals: state.terminals, ready: state.ready, notify: "" }
  if (event.type !== "created" && event.type !== "restarted" && event.type !== "removed"
      && event.type !== "finished" && event.type !== "status" && event.type !== "title")
    return { seq: event.seq, terminals: state.terminals, ready: state.ready, notify: "" }
  var previous = state.terminals[address]
  var next = Object.assign(Object.create(null), state.terminals)
  if (event.type === "created" || event.type === "restarted") {
    if (event.data && event.data.address === address) next[address] = event.data
  } else if (event.type === "removed") {
    delete next[address]
  } else if (previous && event.type === "finished") {
    next[address] = Object.assign({}, previous, { state: "finished", status: null })
  } else if (previous && (event.type === "status" || event.type === "title")) {
    next[address] = Object.assign({}, previous, event.data || {})
  }
  var before = previous && previous.status && category(previous.status.state)
  var after = next[address] && next[address].status && category(next[address].status.state)
  var notify = event.type === "status" && previous && previous.state === "live" && previous.reported === true
    && next[address].state === "live" && next[address].reported === true && connected(address, machines)
    && after !== before && (after === "attention" || after === "completed") ? after : ""
  return { seq: event.seq, terminals: next, ready: state.ready, notify: notify }
}

function visible(state, machines) {
  var result = []
  var terminals = state.terminals
  for (var address in terminals) {
    var terminal = terminals[address]
    if (!terminal || terminal.state !== "live" || terminal.reported !== true || !terminal.status
        || typeof terminal.status.state !== "string" || !connected(address, machines)) continue
    var status = terminal.status
    result.push({
      id: address,
      host: machine(address) || "Local",
      name: String(terminal.name || status.app || address).slice(0, 160),
      status: category(status.state),
      state: String(status.state).slice(0, 80),
      detail: String(status.msg || status.title || "").slice(0, 500),
      cwd: String(terminal.cwd || "").slice(0, 300),
      updatedAt: Number(terminal.status_ms || terminal.created_ms || 0)
    })
  }
  return result
}

function unavailable(machines, online) {
  var result = []
  for (var i = 0; i < machines.length; i++) {
    var m = machines[i]
    if (m && m.temporary !== true && typeof m.name === "string" && (!online || m.state !== "connected"))
      result.push({ name: m.name.slice(0, 160), state: online ? String(m.state || "unavailable").replace(/_/g, " ") : "unavailable" })
  }
  return result
}
