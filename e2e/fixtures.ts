import { expect, test as base } from '@playwright/test';

/**
 * Garde CSP : chaque test échoue si le navigateur signale une violation de la
 * politique de sécurité du contenu. Sans effet en développement (Vite ne pose
 * pas d'en-tête CSP) ; utile en lançant la suite contre un build servi avec les
 * en-têtes de netlify.toml (voir docs/RAPPORT-TESTS.md).
 */
export const test = base.extend<{ cspGuard: void }>({
  cspGuard: [
    async ({ page }, use) => {
      const violations: string[] = [];
      page.on('console', (msg) => {
        const text = msg.text();
        if (text.startsWith('[csp-violation]')) violations.push(text);
      });
      await page.addInitScript(() => {
        document.addEventListener('securitypolicyviolation', (e) => {
          console.log(`[csp-violation] ${e.violatedDirective} ${e.blockedURI} (${location.pathname})`);
        });
      });
      await use();
      expect(violations, 'violations de la politique CSP').toEqual([]);
    },
    { auto: true },
  ],
});

export { expect };
