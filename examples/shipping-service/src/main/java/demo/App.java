package demo;

import com.azure.messaging.eventhubs.EventProcessorClient;
import com.azure.spring.cloud.service.eventhubs.consumer.EventHubsErrorHandler;
import com.azure.spring.cloud.service.eventhubs.consumer.EventHubsRecordMessageListener;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.SmartLifecycle;
import org.springframework.context.annotation.Bean;

/**
 * Sample Event Hubs consumer for the golden path. Spring Cloud Azure builds the
 * EventProcessorClient (and its Blob checkpoint store) from configuration: a
 * connection string locally, Workload Identity on AKS. The OTel agent continues
 * the producer's trace for each event; the only telemetry code is marking a failed event.
 */
@SpringBootApplication
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);

  @Bean
  EventHubsRecordMessageListener onEvent() {
    return ctx -> {
      String body = ctx.getEventData().getBodyAsString();
      try {
        if (body.endsWith(" FAIL")) { // fault injection for SLO drills
          throw new IllegalStateException("simulated processing failure: " + body);
        }
        log.info("order shipped: {}", body);
      } catch (RuntimeException e) {
        // Never let an exception escape: the SDK would stop this partition.
        // Mark the SDK's "process" span instead, so the events-availability SLO
        // counts the failure.
        Span.current().setStatus(StatusCode.ERROR, e.getMessage());
        Span.current().recordException(e);
        log.error("order not shipped: {}", body, e);
      } finally {
        ctx.updateCheckpoint(); // a failed event is not redelivered forever
      }
    };
  }

  @Bean
  EventHubsErrorHandler onError() {
    return ctx -> log.warn("partition {}: {}",
        ctx.getPartitionContext().getPartitionId(), ctx.getThrowable().toString());
  }

  /** Spring Cloud Azure builds the processor but does not start it. */
  @Bean
  SmartLifecycle processorLifecycle(EventProcessorClient processor) {
    return new SmartLifecycle() {
      @Override public void start() { processor.start(); }
      @Override public void stop() { processor.stop(); }
      @Override public boolean isRunning() { return processor.isRunning(); }
    };
  }

  public static void main(String[] args) {
    SpringApplication.run(App.class, args);
  }
}
