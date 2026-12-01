package cl.duoc.pedidos360.bff.security;

/**
 * Reglas de autorización reutilizadas en @PreAuthorize. Se exige el scope OAuth (qué puede hacer
 * la aplicación en nombre del usuario) y el grupo de Cognito (qué puede hacer el usuario).
 */
public final class Authz {

    private static final String ANY_ROLE = "hasAnyRole('CLIENTE','OPERADOR','ADMINISTRADOR')";
    private static final String READ_SCOPE = "hasAuthority('SCOPE_pedidos360/pedidos.read')";
    private static final String WRITE_SCOPE = "hasAuthority('SCOPE_pedidos360/pedidos.write')";

    /** Lectura: cualquier rol del sistema con scope pedidos.read. */
    public static final String READ = READ_SCOPE + " and " + ANY_ROLE;

    /** Escritura permitida a cualquier rol (por ejemplo, crear un pedido). */
    public static final String WRITE_ANY_ROLE = WRITE_SCOPE + " and " + ANY_ROLE;

    /** Escritura de operación diaria: Operador o Administrador. */
    public static final String WRITE_STAFF = WRITE_SCOPE + " and hasAnyRole('OPERADOR','ADMINISTRADOR')";

    /** Escritura reservada al Administrador. */
    public static final String WRITE_ADMIN = WRITE_SCOPE + " and hasRole('ADMINISTRADOR')";

    /** Lectura de operación: Operador o Administrador (por ejemplo, la reportería en tiempo real). */
    public static final String READ_STAFF = READ_SCOPE + " and hasAnyRole('OPERADOR','ADMINISTRADOR')";

    /** Lectura reservada al Administrador (por ejemplo, el estado de las colas de RabbitMQ). */
    public static final String READ_ADMIN = READ_SCOPE + " and hasRole('ADMINISTRADOR')";

    private Authz() {
    }
}
