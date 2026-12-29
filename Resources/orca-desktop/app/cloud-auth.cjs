'use strict';
// Bridge orcad's built-in `orcaAccount.*` runtime RPC and relay status logs to
// the web client's window.api.orcaProfiles / mobile relay status hooks. Runs in
// the shell main process so page reloads never orphan a sign-in flow.

const CLOUD_IPC_CHANNEL = 'orca-shell:cloud-auth';
const CLOUD_EVENT_CHANNEL = 'orca-shell:cloud-auth-event';
const DEFAULT_SIGN_IN_ORIGIN = 'https://login.onorca.dev';
const RELAY_STATUSES = new Set(['connecting', 'registered', 'standby', 'draining', 'offline']);
const SETTLED_PHASES = new Set(['signedIn', 'failed', 'cancelled']);
const ANSI_PATTERN = /\x1b\[[0-9;]*[A-Za-z]/g;
const MAX_LINE_BUFFER = 16384;

function errorText(error) {
  return String((error && error.message) || error || 'Unknown error');
}

function mapServerAuthToProfileAuth(server, activeProfileId, previousAuth, signInOrigin) {
  const stateByServerState = {
    'signed-in': 'connected',
    'signed-out': 'local',
    'reconnect-required': 'reconnect-required',
    'unconfigured': 'unconfigured',
  };
  const configured = Boolean(server) && server.state !== 'unconfigured';
  const state = configured ? (stateByServerState[server.state] || 'local') : 'unconfigured';
  const auth = {
    activeProfileId: activeProfileId || (previousAuth && previousAuth.activeProfileId) || 'local-default',
    configured,
    signInOrigin: signInOrigin || DEFAULT_SIGN_IN_ORIGIN,
    state,
    persistence: state === 'connected' ? 'encrypted' : 'none',
  };
  if (server && server.userId) {
    const sameUser = previousAuth && previousAuth.cloud && previousAuth.cloud.userId === server.userId;
    auth.cloud = {
      cloudProfileId: server.userId,
      userId: server.userId,
      email: server.email || '',
      ...(server.displayName ? { displayName: server.displayName } : {}),
      ...(server.orgId ? { activeOrgId: server.orgId } : {}),
      ...(server.orgName ? { activeOrgName: server.orgName } : {}),
      linkedAt: sameUser ? previousAuth.cloud.linkedAt : Date.now(),
    };
  }
  if (server && Array.isArray(server.organizations)) auth.organizations = server.organizations;
  if (server && server.reason) auth.credentialError = server.reason;
  if (!configured) auth.setupMessage = 'Orca Cloud sign-in is not configured on this server.';
  return auth;
}

function profileSummaryList(auth) {
  const now = Date.now();
  const name = (auth.cloud && (auth.cloud.displayName || auth.cloud.email)) || 'Personal';
  return {
    activeProfileId: auth.activeProfileId,
    multiProfileUi: false,
    profiles: [{
      id: auth.activeProfileId,
      name,
      avatar: { kind: 'initials', initials: (name[0] || 'P').toUpperCase(), color: 'neutral' },
      kind: auth.state === 'connected' ? 'cloud-linked' : 'local',
      createdAt: now,
      updatedAt: now,
      lastOpenedAt: now,
      ...(auth.cloud ? { cloud: auth.cloud } : {}),
    }],
  };
}

function createRelayStatusLineCollector(onStatus) {
  let pending = '';
  return (chunk) => {
    pending = (pending + String(chunk)).slice(-MAX_LINE_BUFFER);
    let index;
    while ((index = pending.indexOf('\n')) !== -1) {
      const line = pending.slice(0, index).replace(ANSI_PATTERN, '').trim();
      pending = pending.slice(index + 1);
      const match = /\[orcad\] relay (connecting|registered|standby|draining|offline)\b/.exec(line);
      if (match) onStatus(match[1]);
    }
  };
}

function createCloudAuthService(options) {
  const callRpc = options.callRpc;
  const openExternal = options.openExternal;
  const emit = options.emit || (() => {});
  const signInOrigin = options.signInOrigin || DEFAULT_SIGN_IN_ORIGIN;
  const activeProfileId = options.activeProfileId || 'local-default';
  let lastServerStatus = null;
  let lastAuth = null;
  let progress = null;
  let activeAttempt = null;
  let connectInFlight = null;
  let relayDetail = { status: 'offline' };

  const setProgress = (next) => {
    progress = next;
    emit({ kind: 'progress', progress });
  };

  const refreshAuthStatus = async () => {
    const server = await callRpc('orcaAccount.status', {}, 10000);
    lastServerStatus = server;
    lastAuth = mapServerAuthToProfileAuth(server, activeProfileId, lastAuth, signInOrigin);
    return lastAuth;
  };

  const runConnect = async () => {
    setProgress({ link: null });
    let flow;
    try {
      try { await refreshAuthStatus(); } catch {}
      const switchAccount = Boolean(
        (lastServerStatus && lastServerStatus.state === 'signed-in') ||
        (lastAuth && lastAuth.state === 'connected')
      );
      flow = await callRpc('orcaAccount.signIn.start', { switchAccount, approveInBrowser: true }, 20000);
    } catch (error) {
      setProgress(null);
      const auth = await refreshAuthStatus().catch(() => lastAuth || mapServerAuthToProfileAuth(null, activeProfileId, null, signInOrigin));
      return { status: 'failed', auth, error: errorText(error) };
    }

    const attempt = {
      flowId: flow.flowId,
      cancelled: false,
      openedUrls: new Set(),
    };
    activeAttempt = attempt;
    let current = flow;
    let finished = false;
    try {
      while (!SETTLED_PHASES.has(current.phase) && !attempt.cancelled) {
        const prompt = current.prompt;
        if (prompt && prompt.kind === 'approve-in-browser' && typeof prompt.verificationUrl === 'string') {
          if (!progress || progress.link !== prompt.verificationUrl) {
            setProgress({ link: prompt.verificationUrl });
          }
          if (!attempt.openedUrls.has(prompt.verificationUrl)) {
            attempt.openedUrls.add(prompt.verificationUrl);
            try { await openExternal(prompt.verificationUrl); } catch {}
          }
        }
        current = await callRpc(
          'orcaAccount.signIn.wait',
          { flowId: attempt.flowId, afterRevision: current.revision },
          35000,
        );
      }
      finished = true;
    } catch (error) {
      if (!attempt.cancelled) {
        setProgress(null);
        const auth = await refreshAuthStatus().catch(() => lastAuth);
        return { status: 'failed', auth: auth || mapServerAuthToProfileAuth(null, activeProfileId, null, signInOrigin), error: errorText(error) };
      }
    } finally {
      if (activeAttempt === attempt) activeAttempt = null;
      setProgress(null);
      if (!finished && !attempt.cancelled) {
        callRpc('orcaAccount.signIn.cancel', { flowId: attempt.flowId }, 15000).catch(() => {});
      }
    }

    const auth = await refreshAuthStatus().catch(() => lastAuth || mapServerAuthToProfileAuth(null, activeProfileId, null, signInOrigin));
    emit({ kind: 'auth' });
    if (current.phase === 'signedIn' || auth.state === 'connected') {
      return {
        status: 'connected', auth, ...profileSummaryList(auth),
      };
    }
    if (attempt.cancelled || current.phase === 'cancelled') {
      return { status: 'cancelled', auth };
    }
    return {
      status: 'failed',
      auth,
      error: current.error || 'Sign-in failed.',
      ...(current.errorCode ? { errorCode: current.errorCode } : {}),
      ...(current.errorParams ? { errorParams: current.errorParams } : {}),
    };
  };

  const handlers = {
    authStatus: () => refreshAuthStatus(),
    connectCurrent: () => {
      if (!connectInFlight) connectInFlight = runConnect().finally(() => { connectInFlight = null; });
      return connectInFlight;
    },
    cancelSignIn: async () => {
      const attempt = activeAttempt;
      setProgress(null);
      if (!attempt) return null;
      attempt.cancelled = true;
      try { await callRpc('orcaAccount.signIn.cancel', { flowId: attempt.flowId }, 15000); } catch {}
      return null;
    },
    signInProgress: async () => progress,
    refreshAuth: async () => {
      const auth = await refreshAuthStatus();
      if (auth.state === 'connected') return { status: 'refreshed', auth, ...profileSummaryList(auth) };
      if (auth.state === 'unconfigured' || auth.state === 'reconnect-required' || auth.state === 'local') {
        return { status: auth.state, auth };
      }
      return { status: 'failed', auth, error: 'Unknown auth state' };
    },
    signOutCurrent: async () => {
      const server = await callRpc('orcaAccount.signOut', {}, 15000);
      lastServerStatus = server;
      lastAuth = mapServerAuthToProfileAuth(server, activeProfileId, lastAuth, signInOrigin);
      emit({ kind: 'auth' });
      return { status: 'signed-out', auth: lastAuth, ...profileSummaryList(lastAuth) };
    },
    selectOrg: async (args) => {
      const orgId = args && typeof args.orgId === 'string' ? args.orgId.trim() : '';
      if (!orgId || orgId.length > 256) throw new Error('Invalid organization id');
      const server = await callRpc('orcaAccount.selectOrg', { orgId }, 15000);
      lastServerStatus = server;
      lastAuth = mapServerAuthToProfileAuth(server, activeProfileId, lastAuth, signInOrigin);
      emit({ kind: 'auth' });
      return { status: 'selected', auth: lastAuth, ...profileSummaryList(lastAuth) };
    },
    getRelayStatus: async () => relayDetail,
  };

  return {
    async handle(method, args) {
      if (!Object.prototype.hasOwnProperty.call(handlers, method)) {
        throw new Error('Unknown cloud-auth method');
      }
      return handlers[method](args);
    },
    setRelayStatus(status) {
      if (!RELAY_STATUSES.has(status) || relayDetail.status === status) return;
      relayDetail = { status };
      emit({ kind: 'relay', detail: relayDetail });
    },
  };
}

module.exports = {
  CLOUD_IPC_CHANNEL,
  CLOUD_EVENT_CHANNEL,
  DEFAULT_SIGN_IN_ORIGIN,
  mapServerAuthToProfileAuth,
  profileSummaryList,
  createRelayStatusLineCollector,
  createCloudAuthService,
};
