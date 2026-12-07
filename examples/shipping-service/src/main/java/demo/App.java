package demo;

import com.azure.messaging.eventhubs.EventProcessorClient;
import com.azure.messaging.eventhubs.EventProcessorClientBuilder;
import com.azure.messaging.eventhubs.checkpointstore.blob.BlobCheckpointStore;
import com.azure.storage.blob.BlobContainerClientBuilder;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.annotation.Bean;

/**
 * Sample Event Hubs consumer for the golden path. The OTel agent continues the
 * producer's trace for each event; the only telemetry code is marking a failed event.
 */
@SpringBootApplication
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);

  /** Checkpoints go to Blob, so a restarted or scaled-out pod resumes where it left off. */
  @Bean(initMethod = "start", destroyMethod = "stop")
  EventProcessorClient processor(
      @Value("${spring.cloud.azure.eventhubs.connection-string}") String connectionString,
      @Value("${spring.cloud.azure.eventhubs.event-hub-name}") String hub,
      @Value("${spring.cloud.azure.eventhubs.consumer.consumer-group}") String consumerGroup,
      @Value("${spring.cloud.azure.eventhubs.processor.checkpoint-store.connection-string}") String storage,
      @Value("${spring.cloud.azure.eventhubs.processor.checkpoint-store.container-name}") String container) {
    var checkpoints = new BlobContainerClientBuilder()
        .connectionString(storage).containerName(container).buildAsyncClient();
    return new EventProcessorClientBuilder()
        .connectionString(connectionString, hub)
        .consumerGroup(consumerGroup)
        .checkpointStore(new BlobCheckpointStore(checkpoints))
        .processEvent(ctx -> {
          String body = ctx.getEventData().getBodyAsString();
          try {
            if (body.endsWith(" FAIL")) { // fault injection for SLO drills
              throw new IllegalStateException("simulated processing failure: " + body);
            }
            log.info("order shipped: {}", body);
          } catch (RuntimeException e) {
            // Never let an exception escape processEvent: the SDK would stop this
            // partition. Mark the SDK's "process" span instead, so the
            // events-availability SLO counts the failure.
            Span.current().setStatus(StatusCode.ERROR, e.getMessage());
            Span.current().recordException(e);
            log.error("order not shipped: {}", body, e);
          } finally {
            ctx.updateCheckpoint(); // a failed event is not redelivered forever
          }
        })
        .processError(ctx -> log.warn("partition {}: {}",
            ctx.getPartitionContext().getPartitionId(), ctx.getThrowable().toString()))
        .buildEventProcessorClient();
  }

  public static void main(String[] args) {
    SpringApplication.run(App.class, args);
  }
}
