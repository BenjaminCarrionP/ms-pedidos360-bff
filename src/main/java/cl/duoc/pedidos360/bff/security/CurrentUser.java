package cl.duoc.pedidos360.bff.security;

import org.springframework.security.core.Authentication;
import org.springframework.security.oauth2.jwt.Jwt;

import java.util.List;

/** Identidad del usuario autenticado, extraída de los claims del access token de Cognito. */
public record CurrentUser(String id, String name, String username, List<String> roles, List<String> scopes) {

    public static final String CLIENTE = "CLIENTE";
    public static final String OPERADOR = "OPERADOR";
    public static final String ADMINISTRADOR = "ADMINISTRADOR";

    public static CurrentUser from(Jwt jwt) {
        // "sub" identifica al usuario de forma estable dentro del User Pool.
        // "email" y "name" los agrega al access token el trigger Pre Token Generation del User Pool;
        // si no están, se usa "username".
        String username = jwt.hasClaim("email") ? jwt.getClaimAsString("email") : jwt.getClaimAsString("username");
        String name = jwt.hasClaim("name") ? jwt.getClaimAsString("name") : username;
        return new CurrentUser(jwt.getSubject(), name, username, CognitoAuthoritiesConverter.roles(jwt),
                CognitoAuthoritiesConverter.scopes(jwt));
    }

    public static CurrentUser from(Authentication authentication) {
        return from((Jwt) authentication.getPrincipal());
    }

    public boolean hasRole(String role) {
        return roles.contains(role);
    }

    /** Operador y Administrador gestionan pedidos de cualquier cliente. */
    public boolean isStaff() {
        return hasRole(OPERADOR) || hasRole(ADMINISTRADOR);
    }

    /** Rol "principal" para decidir qué resumen mostrar en el dashboard. */
    public String mainRole() {
        if (hasRole(ADMINISTRADOR)) return ADMINISTRADOR;
        if (hasRole(OPERADOR)) return OPERADOR;
        if (hasRole(CLIENTE)) return CLIENTE;
        return "SIN_ROL";
    }
}
