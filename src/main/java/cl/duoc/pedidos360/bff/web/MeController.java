package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.security.CurrentUser;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Devuelve lo que el BFF entendió del token ya validado. Útil para demostrar
 * issuer, client_id, vigencia, grupos y scopes en la presentación.
 * Requiere solo un token válido (sin rol), para que un usuario sin grupo vea por qué recibe 403.
 */
@RestController
public class MeController {

    @GetMapping("/api/me")
    public Map<String, Object> me(@AuthenticationPrincipal Jwt jwt) {
        CurrentUser user = CurrentUser.from(jwt);
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("id", user.id());
        body.put("name", user.name());
        body.put("username", user.username());
        body.put("mainRole", user.mainRole());
        body.put("roles", user.roles());
        body.put("scopes", user.scopes());
        body.put("authorities", SecurityContextHolder.getContext().getAuthentication().getAuthorities().stream()
                .map(GrantedAuthority::getAuthority).toList());
        Map<String, Object> token = new LinkedHashMap<>();
        token.put("iss", jwt.getClaimAsString("iss"));
        token.put("client_id", jwt.getClaimAsString("client_id"));
        token.put("token_use", jwt.getClaimAsString("token_use"));
        token.put("issuedAt", jwt.getIssuedAt());
        token.put("expiresAt", jwt.getExpiresAt());
        body.put("token", token);
        return body;
    }
}
