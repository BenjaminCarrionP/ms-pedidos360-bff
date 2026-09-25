package cl.duoc.pedidos360.bff;

import cl.duoc.pedidos360.bff.config.JwtConfig;
import com.nimbusds.jose.JWSAlgorithm;
import com.nimbusds.jose.JWSHeader;
import com.nimbusds.jose.crypto.RSASSASigner;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.springframework.security.oauth2.jose.jws.SignatureAlgorithm;
import org.springframework.security.oauth2.jwt.BadJwtException;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtValidationException;
import org.springframework.security.oauth2.jwt.NimbusJwtDecoder;

import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.interfaces.RSAPublicKey;
import java.time.Instant;
import java.util.Date;
import java.util.List;
import java.util.function.Consumer;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/**
 * Prueba la validación del JWT con tokens firmados de verdad (RS256), con los mismos claims que
 * emite Amazon Cognito: firma, issuer, client_id (audiencia), token_use y vigencia.
 */
class JwtValidationTests {

    static final String ISSUER = "https://cognito-idp.us-east-1.amazonaws.com/us-east-1_TestPool1";
    static final String CLIENT_ID = "4abcdefghijklmnopqrstuvwxy";

    static KeyPair cognitoKey;
    static KeyPair attackerKey;
    static NimbusJwtDecoder decoder;

    @BeforeAll
    static void setUp() throws Exception {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
        generator.initialize(2048);
        cognitoKey = generator.generateKeyPair();
        attackerKey = generator.generateKeyPair();
        decoder = NimbusJwtDecoder.withPublicKey((RSAPublicKey) cognitoKey.getPublic())
                .signatureAlgorithm(SignatureAlgorithm.RS256).build();
        decoder.setJwtValidator(JwtConfig.tokenValidator(ISSUER, List.of(CLIENT_ID)));
    }

    /** Access token con los claims típicos de Cognito; "custom" permite alterar alguno. */
    static String token(KeyPair key, Consumer<JWTClaimsSet.Builder> custom) throws Exception {
        JWTClaimsSet.Builder claims = new JWTClaimsSet.Builder()
                .issuer(ISSUER)
                .subject("user-123")
                .claim("client_id", CLIENT_ID)
                .claim("token_use", "access")
                .claim("username", "user-123")
                .claim("cognito:groups", List.of("CLIENTE"))
                .claim("scope", "openid pedidos360/pedidos.read pedidos360/pedidos.write")
                .issueTime(Date.from(Instant.now().minusSeconds(300)))
                .expirationTime(Date.from(Instant.now().plusSeconds(3600)));
        custom.accept(claims);
        SignedJWT jwt = new SignedJWT(new JWSHeader(JWSAlgorithm.RS256), claims.build());
        jwt.sign(new RSASSASigner(key.getPrivate()));
        return jwt.serialize();
    }

    static String validToken() throws Exception {
        return token(cognitoKey, c -> { });
    }

    @Test
    void accessTokenValidoEsAceptado() throws Exception {
        Jwt jwt = decoder.decode(validToken());
        assertThat(jwt.getSubject()).isEqualTo("user-123");
        assertThat(jwt.getClaimAsStringList("cognito:groups")).containsExactly("CLIENTE");
    }

    @Test
    void firmaDeOtraLlaveEsRechazada() throws Exception {
        String forged = token(attackerKey, c -> c.claim("cognito:groups", List.of("ADMINISTRADOR")));
        assertThatThrownBy(() -> decoder.decode(forged)).isInstanceOf(BadJwtException.class)
                .hasMessageContaining("signature");
    }

    @Test
    void tokenAlteradoEsRechazado() throws Exception {
        String[] parts = validToken().split("\\.");
        // Se reemplaza el payload (por ejemplo, para autoasignarse el grupo ADMINISTRADOR) sin volver a firmar.
        String adminPayload = token(cognitoKey, c -> c.claim("cognito:groups", List.of("ADMINISTRADOR"))).split("\\.")[1];
        String tampered = parts[0] + "." + adminPayload + "." + parts[2];
        assertThatThrownBy(() -> decoder.decode(tampered)).isInstanceOf(BadJwtException.class);
    }

    @Test
    void issuerDeOtroUserPoolEsRechazado() throws Exception {
        String other = token(cognitoKey, c -> c.issuer("https://cognito-idp.us-east-1.amazonaws.com/us-east-1_OtroPool"));
        assertThatThrownBy(() -> decoder.decode(other)).isInstanceOf(JwtValidationException.class)
                .hasMessageContaining("iss");
    }

    @Test
    void tokenDeOtroAppClientEsRechazado() throws Exception {
        String other = token(cognitoKey, c -> c.claim("client_id", "otraaplicacion000000000000"));
        assertThatThrownBy(() -> decoder.decode(other)).isInstanceOf(JwtValidationException.class)
                .hasMessageContaining("client_id");
    }

    @Test
    void idTokenEnviadoComoBearerEsRechazado() throws Exception {
        // El ID token de Cognito trae aud = client_id y token_use = id: no sirve para llamar a la API.
        String idToken = token(cognitoKey, c -> c.claim("token_use", "id").claim("client_id", null).audience(CLIENT_ID));
        assertThatThrownBy(() -> decoder.decode(idToken)).isInstanceOf(JwtValidationException.class)
                .hasMessageContaining("token_use");
    }

    @Test
    void tokenExpiradoEsRechazado() throws Exception {
        String expired = token(cognitoKey, c -> c.expirationTime(Date.from(Instant.now().minusSeconds(120))));
        assertThatThrownBy(() -> decoder.decode(expired)).isInstanceOf(JwtValidationException.class)
                .hasMessageContaining("expired");
    }

    @Test
    void toleraDesfaseDeRelojMenorA60Segundos() throws Exception {
        Jwt jwt = decoder.decode(token(cognitoKey, c -> c.expirationTime(Date.from(Instant.now().minusSeconds(30)))));
        assertThat(jwt).isNotNull();
    }
}
