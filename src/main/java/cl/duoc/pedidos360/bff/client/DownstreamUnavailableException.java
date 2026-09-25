package cl.duoc.pedidos360.bff.client;

public class DownstreamUnavailableException extends RuntimeException {
    public DownstreamUnavailableException(String serviceName) {
        super("El servicio " + serviceName + " no está disponible");
    }
}
