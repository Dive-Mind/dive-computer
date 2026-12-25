/* global it, expect, __dirname */
const fs = require('fs');
const path = require('path');

const { LGPL_2_1 } = require('./licence-text');

// La LGPL demande de fournir son texte avec l'app : celui de la page « Licences » est celui du module, mot pour mot.
it('carries the licence of the module word for word', () => {
  expect(LGPL_2_1).toBe(fs.readFileSync(path.join(__dirname, 'LICENSE'), 'utf8'));
});
