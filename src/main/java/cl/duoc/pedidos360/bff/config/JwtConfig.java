package cl.duoc.pedidos360.bff.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.oauth2.core.DelegatingOAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2Error;
import org.springframework.security.oauth2.core.OAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2TokenValidatorResult;
import org.springframework.security.oauth2.jose.jws.SignatureAlgorithm;
import org.springframework.security.oauth2.jwt.*;

import java.time.Duration;
import java.util.Collection;
import java.util.List;

/**
 * Validación del JWT emitido por el IDaaS: Amazon Cognito en la nube o Keycloak en la demo local (defensa en profundidad: el API Gateway ya lo validó,
 * pero el BFF no confía en nadie y lo vuelve a validar completo).
 *
 * <ol>
 *   <li><b>Firma</b>: RS256 contra las llaves públicas (JWKS) que el User Pool publica en
 *       {issuer}/.well-known/jwks.json (descubiertas vía {issuer}/.well-known/openid-configuration), o en
 *       pedidos360.jwk-set-uri si se configura (demo local: el issuer público no se alcanza desde el contenedor).</li>
 *   <li><b>Issuer</b>: el claim "iss" debe ser exactamente el User Pool configurado.</li>
 *   <li><b>Audiencia</b>: los access tokens de Cognito no traen "aud"; la aplicación destinataria va en
 *       "client_id", que debe ser el App Client de Pedidos360.</li>
 *   <li><b>Tipo de token</b>: "token_use" debe ser "access" (se rechazan ID tokens enviados como Bearer).</li>
 *   <li><b>Vigencia</b>: "exp" y "nbf" con una tolerancia de reloj de 60 segundos.</li>
 * </ol>
 */
@Configuration
public class JwtConfig {

    static final Duration CLOCK_SKEW = Duration.ofSeconds(60);

    @Bean
    JwtDecoder jwtDecoder(BffProperties props) {
        // Se resuelve en la primera petición: así el BFF arranca aunque Cognito no responda en ese instante.
        return new SupplierJwtDecoder(() -> {
            boolean jwksExplicito = props.jwkSetUri() != null && !props.jwkSetUri().isBlank();
            NimbusJwtDecoder decoder = (jwksExplicito
                    ? NimbusJwtDecoder.withJwkSetUri(props.jwkSetUri())
                    : NimbusJwtDecoder.withIssuerLocation(props.issuerUri()))
                    .jwsAlgorithm(SignatureAlgorithm.RS256)
                    .build();
            decoder.setJwtValidator(tokenValidator(props.issuerUri(), props.clientIds()));
            return decoder;
        });
    }

    /** Cadena de validaciones de claims. Es pública para poder probarla de forma aislada. */
    public static OAuth2TokenValidator<Jwt> tokenValidator(String issuer, Collection<String> clientIds) {
        List<OAuth2TokenValidator<Jwt>> validators = List.of(
                new JwtTimestampValidator(CLOCK_SKEW),
                new JwtIssuerValidator(issuer),
                tokenUseValidator(),
                clientIdValidator(clientIds));
        return new DelegatingOAuth2TokenValidator<>(validators);
    }

    static OAuth2TokenValidator<Jwt> tokenUseValidator() {
        return jwt -> "access".equals(jwt.getClaimAsString("token_use"))
                ? OAuth2TokenValidatorResult.success()
                : OAuth2TokenValidatorResult.failure(new OAuth2Error("invalid_token",
                "The token_use claim is not valid: se esperaba un access token", null));
    }

    static OAuth2TokenValidator<Jwt> clientIdValidator(Collection<String> clientIds) {
        return jwt -> {
            String clientId = jwt.getClaimAsString("client_id");
            List<String> aud = jwt.getAudience();
            boolean ok = (clientId != null && clientIds.contains(clientId))
                    || (aud != null && aud.stream().anyMatch(clientIds::contains));
            return ok ? OAuth2TokenValidatorResult.success()
                    : OAuth2TokenValidatorResult.failure(new OAuth2Error("invalid_token",
                    "The client_id claim is not valid: el token fue emitido para otra aplicación", null));
        };
    }
}
