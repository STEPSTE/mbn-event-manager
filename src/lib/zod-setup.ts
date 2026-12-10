import { config } from 'zod';

// Zod v4 sonde `Function('')` pour activer sa compilation JIT. La CSP de
// production (script-src 'self', sans 'unsafe-eval') le refuse : le mode
// jitless évite la sonde et les rapports de violation associés.
config({ jitless: true });
