package cl.duoc.pedidos360.bff.security;

import org.springframework.core.convert.converter.Converter;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.oauth2.jwt.Jwt;

import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Locale;

/**
 * Traduce los claims del access token de Amazon Cognito a authorities de Spring Security:
 * <ul>
 *   <li>"cognito:groups" (grupos del User Pool) → ROLE_CLIENTE, ROLE_OPERADOR, ROLE_ADMINISTRADOR</li>
 *   <li>"scope" (separados por espacio) → SCOPE_pedidos360/pedidos.read, SCOPE_pedidos360/pedidos.write, ...</li>
 * </ul>
 */
public class CognitoAuthoritiesConverter implements Converter<Jwt, Collection<GrantedAuthority>> {

    public static final String GROUPS_CLAIM = "cognito:groups";
    public static final String SCOPE_CLAIM = "scope";

    @Override
    public Collection<GrantedAuthority> convert(Jwt jwt) {
        List<GrantedAuthority> authorities = new ArrayList<>();
        for (String role : roles(jwt)) {
            authorities.add(new SimpleGrantedAuthority("ROLE_" + role));
        }
        for (String scope : scopes(jwt)) {
            authorities.add(new SimpleGrantedAuthority("SCOPE_" + scope));
        }
        return authorities;
    }

    public static List<String> roles(Jwt jwt) {
        List<String> groups = jwt.getClaimAsStringList(GROUPS_CLAIM);
        if (groups == null) {
            return List.of();
        }
        // Acepta "Administrador", "ADMINISTRADOR" o "ROLE_ADMINISTRADOR" como nombre de grupo.
        return groups.stream()
                .map(g -> g.toUpperCase(Locale.ROOT).replaceFirst("^ROLE_", ""))
                .distinct()
                .toList();
    }

    public static List<String> scopes(Jwt jwt) {
        String scope = jwt.getClaimAsString(SCOPE_CLAIM);
        if (scope == null || scope.isBlank()) {
            return List.of();
        }
        return List.of(scope.trim().split("\\s+"));
    }
}
