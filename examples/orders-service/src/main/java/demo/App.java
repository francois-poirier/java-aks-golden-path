package demo;
import com.azure.messaging.eventhubs.*;
import jakarta.annotation.PreDestroy;
import java.util.List;
import org.slf4j.*;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

/**
 * Sample service for the golden path smoke test. It has no telemetry code on purpose.
 * Fault injection for SLO drills (make slo-drill): ?fail=http answers 500,
 * ?fail=event sends an event the consumer fails to process.
 */
@SpringBootApplication
@RestController
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);
  private final JdbcTemplate jdbc;
  private final EventHubProducerClient producer;
  public App(JdbcTemplate jdbc, @Value("${spring.cloud.azure.eventhubs.connection-string}") String cs,
             @Value("${spring.cloud.azure.eventhubs.event-hub-name}") String hub) { this.jdbc = jdbc;
    this.producer = new EventHubClientBuilder().connectionString(cs, hub).buildProducerClient();
  }

  @PreDestroy
  void close() { producer.close(); }

  @GetMapping("/order")
  public String order(@RequestParam(required = false) String fail) {
    String now = jdbc.queryForObject("SELECT CONVERT(varchar, SYSDATETIME())", String.class);
    if ("http".equals(fail)) {
      throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR, "simulated failure");
    }
    producer.send(List.of(new EventData("order " + now + ("event".equals(fail) ? " FAIL" : ""))));
    log.info("order processed at {}", now);
    return "ok " + now;
  }
  public static void main(String[] a) { SpringApplication.run(App.class, a); }
}
