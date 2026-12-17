// The hands' side of the brain contract (os/cloud/brain/src/hands.ts): Bearer HANDS_TOKEN on every call.
//   GET  /hands/runs/:runId          -> HandsBatch
//   POST /hands/claim {provider,max} -> HandsBatch | {refused}
//   POST /hands/jobs/:jobId/outcome  {status, prUrl?, note?}
//   POST /hands/usage                {weeklyUsedPct, resetsAt?}   (resetsAt epoch ms)
//   GET  /hands/leases[?run=id]      -> {leases}  HANDS-COORD controller leases
export function brainClient({ url, token, runId, fetchImpl = fetch }) {
  if (!url || !token) throw new Error('BRAIN_URL and HANDS_TOKEN are required (or use --dry-run)');
  const base = url.replace(/\/+$/, '');
  async function call(method, path, body) {
    const res = await fetchImpl(`${base}${path}`, {
      method,
      headers: { authorization: `Bearer ${token}`, ...(runId ? { 'x-hands-run': runId } : {}), ...(body ? { 'content-type': 'application/json' } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    const text = await res.text();
    let data = null;
    try {
      data = text ? JSON.parse(text) : null;
    } catch {
      data = { raw: text.slice(0, 200) };
    }
    if (!res.ok) throw Object.assign(new Error(`brain ${method} ${path} -> ${res.status}`), { status: res.status, data });
    return data;
  }
  return {
    call,
    getRun: (runId) => call('GET', `/hands/runs/${encodeURIComponent(runId)}`),
    /** auth 'api': this Mac runs on the API key, so it gets PR repairs only and no weekly plan limit applies (only while the release is live) */
    claim: (provider, max, auth) => call('POST', '/hands/claim', { provider, max, ...(auth ? { auth } : {}) }),
    outcome: (jobId, o) => call('POST', `/hands/jobs/${encodeURIComponent(jobId)}/outcome`, o),
    usage: (u) => call('POST', '/hands/usage', u),
    /** HANDS-COORD: the live controller leases ({leases:[{repo, holder, expiresAt}]}) */
    leases: () => call('GET', `/hands/leases${runId ? `?run=${encodeURIComponent(runId)}` : ''}`),
    /** the forwarder's meter: one API response's usage, or {jobId, started: true} when a job begins */
    meter: (m) => call('POST', '/hands/meter', m),
  };
}

/** Offline brain for --dry-run: serves a fixture batch and records what the run reports. */
export function recordingBrain(batch) {
  const outcomes = [];
  const usageReports = [];
  return {
    outcomes,
    usageReports,
    getRun: async () => batch,
    claim: async () => batch,
    // a fixture batch may carry `leases` to exercise HANDS-COORD offline
    leases: async () => ({ leases: batch.leases ?? [] }),
    outcome: async (jobId, o) => {
      outcomes.push({ jobId, ...o });
      return { ok: true };
    },
    usage: async (u) => {
      usageReports.push(u);
      return { ok: true };
    },
    meters: [],
    meter: async function (m) {
      this.meters.push(m);
      return { ok: true };
    },
  };
}
