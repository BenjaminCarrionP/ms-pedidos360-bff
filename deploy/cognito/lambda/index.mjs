// Triggers del User Pool de Pedidos360 (una sola función para dos eventos).
//
// 1) PostConfirmation_ConfirmSignUp: toda cuenta que se registra sola desde el login de Cognito
//    queda en el grupo CLIENTE. Operador y Administrador solo los asigna un administrador.
// 2) TokenGeneration_* (Pre Token Generation V2): agrega "email" y "name" al access token, para que
//    el BFF sepa quién es el usuario sin tener que llamar a Cognito en cada petición.
import { AdminAddUserToGroupCommand, CognitoIdentityProviderClient } from '@aws-sdk/client-cognito-identity-provider';

const cognito = new CognitoIdentityProviderClient({});
const DEFAULT_GROUP = process.env.DEFAULT_GROUP ?? 'CLIENTE';

export const handler = async (event) => {
  if (event.triggerSource === 'PostConfirmation_ConfirmSignUp') {
    await cognito.send(new AdminAddUserToGroupCommand({
      UserPoolId: event.userPoolId,
      Username: event.userName,
      GroupName: DEFAULT_GROUP,
    }));
    console.log(`Usuario ${event.userName} agregado al grupo ${DEFAULT_GROUP}`);
  }

  if (event.triggerSource?.startsWith('TokenGeneration_')) {
    const attrs = event.request.userAttributes ?? {};
    event.response = {
      claimsAndScopeOverrideDetails: {
        accessTokenGeneration: {
          claimsToAddOrOverride: {
            email: attrs.email ?? '',
            name: attrs.name ?? attrs.email ?? '',
          },
        },
      },
    };
  }

  return event;
};
