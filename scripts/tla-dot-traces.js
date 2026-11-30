#!/usr/bin/env node
const fs = require('fs');

const dotPath = process.argv[2];
if (!dotPath) {
  console.error('usage: tla-dot-traces.js <graph.dot>');
  process.exit(2);
}

const lines = fs.readFileSync(dotPath, 'utf8').split('\n');

function unquote(value) {
  return JSON.parse('"' + value + '"');
}

function parseState(label) {
  const text = unquote(label);
  const lineFor = (name) => text.split('\n').find((line) => line.includes('/\\ ' + name + ' = '));
  const stateLine = lineFor('state');
  const currentLine = lineFor('current');
  if (!stateLine || !currentLine) throw new Error('state/current not found');
  const stateText = stateLine.split('state = ')[1].replace(/^\(|\)$/g, '');
  const currentText = currentLine.split('current = ')[1].replace(/^\(|\)$/g, '');
  const states = {};
  const currents = {};
  for (const part of stateText.split(' @@ ')) {
    const match = part.match(/^(\w+) :> <<(.*)>>$/);
    if (!match) throw new Error('bad state part: ' + part);
    states[match[1]] = match[2].split(',').map((value) => value.trim().replace(/^"|"$/g, ''));
  }
  for (const part of currentText.split(' @@ ')) {
    const match = part.match(/^(\w+) :> (\d+)$/);
    if (!match) throw new Error('bad current part: ' + part);
    currents[match[1]] = Number(match[2]);
  }
  return { states, currents };
}

const nodes = new Map();
const edges = [];
let initNode = null;

for (const line of lines) {
  const edge = line.match(/^(\S+) -> (\S+) \[label="((?:[^"\\]|\\.)*)"(?:,.*)?\];?$/);
  if (edge) {
    edges.push({ from: edge[1], to: edge[2], label: unquote(edge[3]) });
    continue;
  }
  const node = line.match(/^(\S+) \[label="((?:[^"\\]|\\.)*)"(?:,.*)?\];?$/);
  if (node) {
    nodes.set(node[1], parseState(node[2]));
    if (line.includes('style = filled')) initNode = node[1];
  }
}

if (!initNode) {
  const incoming = new Set(edges.map((edge) => edge.to));
  initNode = [...nodes.keys()].find((id) => !incoming.has(id));
}
if (!initNode) throw new Error('initial node not found');

const adjacency = new Map();
for (const edge of edges) {
  if (!adjacency.has(edge.from)) adjacency.set(edge.from, []);
  adjacency.get(edge.from).push(edge);
}

function shortestPath(target) {
  if (target === initNode) return [];
  const queue = [initNode];
  const parent = new Map([[initNode, null]]);
  for (let index = 0; index < queue.length; index += 1) {
    const current = queue[index];
    for (const edge of adjacency.get(current) || []) {
      if (parent.has(edge.to)) continue;
      parent.set(edge.to, edge);
      if (edge.to === target) {
        const path = [];
        let cursor = target;
        while (cursor !== initNode) {
          const step = parent.get(cursor);
          path.unshift(step);
          cursor = step.from;
        }
        return path;
      }
      queue.push(edge.to);
    }
  }
  return null;
}

const eventNames = {
  StartTask: 'start',
  Dispatch: 'dispatch',
  AgentReady: 'agent_ready',
  Complete: 'complete',
  Fail: 'fail',
  RequestCancel: 'cancel',
  CancelAgain: 'cancel_again',
  TeardownComplete: 'teardown_complete',
  HostRestart: 'host_restart',
  Resume: 'resume',
};

function eventFor(edge) {
  const eventName = eventNames[edge.label];
  if (!eventName) throw new Error('unsupported action label: ' + edge.label);
  const from = nodes.get(edge.from);
  const to = nodes.get(edge.to);
  if (!from || !to) throw new Error('missing node for edge ' + edge.label);

  if (edge.label === 'StartTask' || edge.label === 'Resume') {
    const task = Object.keys(to.currents).find(
      (name) => to.currents[name] > from.currents[name],
    );
    if (!task) throw new Error('no started task for ' + edge.label);
    const attemptIndex = to.currents[task];
    return {
      task,
      attempt: attemptIndex,
      event: eventName,
      expected: to.states[task][attemptIndex - 1],
    };
  }

  if (edge.label === 'CancelAgain') {
    const candidates = Object.keys(from.currents).filter(
      (name) =>
        from.currents[name] > 0 &&
        from.states[name][from.currents[name] - 1] === 'cancelling',
    );
    if (candidates.length !== 1) {
      throw new Error('ambiguous CancelAgain task');
    }
    const task = candidates[0];
    return {
      task,
      attempt: from.currents[task],
      event: eventName,
      expected: 'cancelling',
    };
  }

  const task = Object.keys(from.states).find(
    (name) => from.states[name].join('|') !== to.states[name].join('|'),
  );
  if (!task) throw new Error('no state change for ' + edge.label);
  const attemptIndex = from.currents[task];
  return {
    task,
    attempt: attemptIndex,
    event: eventName,
    expected: to.states[task][attemptIndex - 1],
  };
}

function pathEvents(path) {
  const events = [];
  for (const edge of path) {
    const event = eventFor(edge);
    events.push({
      task_id: event.task,
      attempt_id: `${event.task}-a${event.attempt}`,
      event: event.event,
      expected_state: event.expected,
    });
  }
  return events;
}

const seen = new Set();
const traces = [];
for (const edge of edges) {
  const path = shortestPath(edge.from);
  if (!path) continue;
  const events = pathEvents([...path, edge]);
  if (!events) continue;
  const key = JSON.stringify(events);
  if (seen.has(key)) continue;
  seen.add(key);
  traces.push({ trace_id: `tla-${traces.length + 1}`, events });
}

console.error(`edges=${edges.length} traces=${traces.length}`);

for (const trace of traces) {
  for (const event of trace.events) {
    console.log(JSON.stringify({ trace_id: trace.trace_id, ...event }));
  }
}
