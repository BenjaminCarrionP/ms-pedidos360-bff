// Pruebas de la Lambda de triggers. Ejecutar con: node --test deploy/cognito/lambda/
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { handler } from './index.mjs';

const tokenEvent = (groups) => ({
  version: '2',
  triggerSource: 'TokenGeneration_HostedAuth',
  userPoolId: 'us-east-1_TEST',
  userName: 'abc-123',
  request: {
    userAttributes: { sub: 'abc-123', email: 'admin@pedidos360.cl', name: 'Admin Demo' },
    groupConfiguration: { groupsToOverride: groups, iamRolesToOverride: [], preferredRole: null },
    scopes: ['openid', 'pedidos360/pedidos.read', 'pedidos360/pedidos.write'],
  },
  response: { claimsAndScopeOverrideDetails: null },
});

test('conserva los grupos del usuario en el token (si no, Cognito los elimina)', async () => {
  const out = await handler(tokenEvent(['ADMINISTRADOR']));
  assert.deepEqual(out.response.claimsAndScopeOverrideDetails.groupOverrideDetails.groupsToOverride, ['ADMINISTRADOR']);
});

test('agrega email y name al access token', async () => {
  const out = await handler(tokenEvent(['CLIENTE']));
  assert.deepEqual(out.response.claimsAndScopeOverrideDetails.accessTokenGeneration.claimsToAddOrOverride, {
    email: 'admin@pedidos360.cl',
    name: 'Admin Demo',
  });
});

test('no toca los scopes', async () => {
  const out = await handler(tokenEvent(['OPERADOR']));
  const access = out.response.claimsAndScopeOverrideDetails.accessTokenGeneration;
  assert.equal(access.scopesToAdd, undefined);
  assert.equal(access.scopesToSuppress, undefined);
});

test('usuario sin grupos queda sin grupos (no se inventan roles)', async () => {
  const out = await handler(tokenEvent([]));
  assert.deepEqual(out.response.claimsAndScopeOverrideDetails.groupOverrideDetails.groupsToOverride, []);
});
