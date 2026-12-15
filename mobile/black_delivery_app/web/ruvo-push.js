(() => {
  const role = location.pathname.match(/^\/app\/(order|rider)\/?$/)?.[1];
  const scope = role && `/app/${role}/`;
  let registration;
  let applicationServerKey;
  const supported = role && 'serviceWorker' in navigator && 'PushManager' in window;
  const encode = sub => {
    const { endpoint, keys } = sub.toJSON();
    return 'webpush:' + JSON.stringify({ endpoint, keys });
  };
  let preparing = false;
  function prepare() {
    if (!supported || preparing || registration?.active && applicationServerKey) return;
    preparing = true;
    Promise.all([
      navigator.serviceWorker.register('/app/ruvo-push-worker.js', { scope }),
      fetch('/app/push-key.json').then(response => {
        if (!response.ok) throw new Error('Push key is unavailable');
        return response.json();
      }),
    ]).then(([worker, config]) => {
      const b64 = config.publicKey.replace(/-/g, '+').replace(/_/g, '/');
      const key = b64 + '='.repeat((4 - b64.length % 4) % 4);
      applicationServerKey = Uint8Array.from(atob(key), char => char.charCodeAt(0));
      registration = worker;
    }).catch(() => {}).finally(() => { preparing = false; });
  }

  prepare();
  window.addEventListener('online', prepare);

  window.ruvoEnableWebPush = async () => {
    if (/iPhone|iPad|iPod/.test(navigator.userAgent) &&
        !navigator.standalone && !matchMedia('(display-mode: standalone)').matches) {
      throw new Error('HOME_SCREEN');
    }
    if (!supported) throw new Error('UNSUPPORTED');
    if (!registration?.active || !applicationServerKey) {
      prepare();
      throw new Error('NOT_READY');
    }

    if (typeof Notification !== 'undefined' && Notification.permission === 'denied') {
      throw new Error('PERMISSION_DENIED');
    }

    const existing = await registration.pushManager.getSubscription();
    if (existing) {
      return encode(existing);
    }

    // Call subscribe directly from the tap. Safari requires user activation.
    try {
      return encode(await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey,
      }));
    } catch (err) {
      if (err && err.name === 'InvalidStateError') {
        const stale = await registration.pushManager.getSubscription();
        if (stale) {
          await stale.unsubscribe();
        }
        return encode(await registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey,
        }));
      }
      throw err;
    }
  };

  const currentSubscription = async () => {
    const worker = registration || (supported && await navigator.serviceWorker.getRegistration(scope));
    return worker && await worker.pushManager.getSubscription();
  };

  window.ruvoCurrentWebPush = async () => {
    const subscription = await currentSubscription();
    return subscription ? encode(subscription) : '';
  };

  window.ruvoDisableWebPush = async () => {
    const subscription = await currentSubscription();
    if (!subscription) return '';
    const token = encode(subscription);
    await subscription.unsubscribe();
    return token;
  };

  // Persistent unlocked Web Audio API ring synthesizer for Web PWA (iOS Safari + Android Chrome safe)
  let ringCtx = null;
  let ringInterval = null;
  let ringTimeout = null;
  let activeOscs = [];

  function ensureUnlockedAudioCtx() {
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    if (!AudioCtx) return null;
    if (!ringCtx || ringCtx.state === 'closed') {
      ringCtx = new AudioCtx();
    }
    if (ringCtx.state === 'suspended') {
      ringCtx.resume().catch(() => {});
    }
    return ringCtx;
  }

  // Unlock AudioContext on first user interaction so incoming order alerts play sound on mobile browsers
  ['pointerdown', 'touchstart', 'keydown'].forEach(ev => {
    window.addEventListener(ev, () => {
      try { ensureUnlockedAudioCtx(); } catch (_) {}
    }, { passive: true });
  });

  window.ruvoStopRing = () => {
    if (ringInterval) { clearInterval(ringInterval); ringInterval = null; }
    if (ringTimeout) { clearTimeout(ringTimeout); ringTimeout = null; }
    for (const osc of activeOscs) {
      try { osc.stop(); osc.disconnect(); } catch (_) {}
    }
    activeOscs = [];
  };

  window.ruvoPlayRing = (style, durationMs) => {
    window.ruvoStopRing();
    if (style === 'silent') return;
    const ctx = ensureUnlockedAudioCtx();
    if (!ctx) return;
    const safeMs = Math.max(1500, Math.min(30000, Number(durationMs) || 10000));
    try {
      const tone = (freq, start, dur, wave, vol) => {
        const osc = ctx.createOscillator();
        const gain = ctx.createGain();
        osc.type = wave;
        osc.frequency.value = freq;
        const t0 = ctx.currentTime + start;
        gain.gain.setValueAtTime(0.001, t0);
        gain.gain.linearRampToValueAtTime(vol, t0 + 0.018);
        gain.gain.setValueAtTime(vol, t0 + Math.max(0.025, dur - 0.025));
        gain.gain.exponentialRampToValueAtTime(0.001, t0 + dur);
        osc.connect(gain);
        gain.connect(ctx.destination);
        osc.start(t0);
        osc.stop(t0 + dur + 0.01);
        activeOscs.push(osc);
        osc.onended = () => {
          activeOscs = activeOscs.filter(x => x !== osc);
        };
      };
      const playCycle = () => {
        if (!ringCtx || ringCtx.state === 'closed') return;
        if (ringCtx.state === 'suspended') { ringCtx.resume().catch(() => {}); }
        if (style === 'kitchen_bell') {
          tone(1046.5, 0.02, 0.22, 'sine', 0.35);
          tone(1318.5, 0.26, 0.22, 'sine', 0.35);
          tone(1568.0, 0.50, 0.36, 'sine', 0.40);
        } else if (style === 'alarm_siren' || style === 'alarm') {
          for (let i = 0; i < 3; i++) {
            tone(920, 0.02 + i * 0.28, 0.13, 'triangle', 0.32);
            tone(680, 0.16 + i * 0.28, 0.12, 'triangle', 0.32);
          }
        } else if (style === 'door_chime' || style === 'notification') {
          tone(587.3, 0.02, 0.28, 'sine', 0.32);
          tone(784.0, 0.24, 0.28, 'sine', 0.35);
          tone(1046.5, 0.46, 0.48, 'sine', 0.40);
        } else {
          for (let i = 0; i < 4; i++) {
            tone(880, 0.02 + i * 0.19, 0.14, 'triangle', 0.28);
            tone(1174.7, 0.09 + i * 0.19, 0.12, 'triangle', 0.24);
          }
        }
      };
      playCycle();
      ringInterval = setInterval(playCycle, 1250);
      ringTimeout = setTimeout(() => window.ruvoStopRing(), safeMs);
    } catch (_) {}
  };
})();
