// Triggers del User Pool de Pedidos360 (una sola función para dos eventos).
//
// 1) PostConfirmation_ConfirmSignUp: toda cuenta que se registra sola desde el login de Cognito
//    queda en el grupo CLIENTE. Operador y Administrador solo los asigna un administrador.
// 2) TokenGeneration_* (Pre Token Generation V2): agrega "email" y "name" al access token, para que
//    el BFF sepa quién es el usuario sin tener que llamar a Cognito en cada petición.
//
// OJO (V2): si la respuesta no incluye groupOverrideDetails, Cognito ELIMINA "cognito:groups" de los
// tokens. Por eso se devuelven los mismos grupos que llegan en request.groupConfiguration.
const DEFAULT_GROUP = process.env.DEFAULT_GROUP ?? 'CLIENTE';

export const handler = async (event) => {
  if (event.triggerSource === 'PostConfirmation_ConfirmSignUp') {
    // Import diferido: el SDK viene incluido en el runtime de Lambda y solo se necesita aquí.
    const { AdminAddUserToGroupCommand, CognitoIdentityProviderClient } =
      await import('@aws-sdk/client-cognito-identity-provider');
    await new CognitoIdentityProviderClient({}).send(new AdminAddUserToGroupCommand({
      UserPoolId: event.userPoolId,
      Username: event.userName,
      GroupName: DEFAULT_GROUP,
    }));
    console.log(`Usuario ${event.userName} agregado al grupo ${DEFAULT_GROUP}`);
  }

  if (event.triggerSource?.startsWith('TokenGeneration_')) {
    const attrs = event.request.userAttributes ?? {};
    const groups = event.request.groupConfiguration ?? {};
    event.response = {
      claimsAndScopeOverrideDetails: {
        accessTokenGeneration: {
          claimsToAddOrOverride: {
            email: attrs.email ?? '',
            name: attrs.name ?? attrs.email ?? '',
          },
        },
        // Mantener los grupos (roles) tal como están en el User Pool.
        groupOverrideDetails: {
          groupsToOverride: groups.groupsToOverride ?? [],
          iamRolesToOverride: groups.iamRolesToOverride ?? [],
          ...(groups.preferredRole ? { preferredRole: groups.preferredRole } : {}),
        },
      },
    };
  }

  return event;
};
