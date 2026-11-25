// Browser tracing: page load, clicks and fetch calls become spans; fetch adds a traceparent header,
// so a click continues into the web server, the chatbot and the database as one trace.
import { trace, context } from '@opentelemetry/api';
import { WebTracerProvider } from '@opentelemetry/sdk-trace-web';
import { BatchSpanProcessor } from '@opentelemetry/sdk-trace-base';
import { resourceFromAttributes } from '@opentelemetry/resources';
import { OTLPTraceExporter } from '@opentelemetry/exporter-trace-otlp-http';
import { ZoneContextManager } from '@opentelemetry/context-zone';
import { registerInstrumentations } from '@opentelemetry/instrumentation';
import { DocumentLoadInstrumentation } from '@opentelemetry/instrumentation-document-load';
import { FetchInstrumentation } from '@opentelemetry/instrumentation-fetch';
import { UserInteractionInstrumentation } from '@opentelemetry/instrumentation-user-interaction';

// Same-origin path: the web server forwards it to the Collector, which is never exposed.
const exporter = new OTLPTraceExporter({ url: '/otlp/v1/traces' });

const provider = new WebTracerProvider({
  resource: resourceFromAttributes({ 'service.name': 'coolfix-web-browser' }),
  spanProcessors: [new BatchSpanProcessor(exporter)],
});
provider.register({ contextManager: new ZoneContextManager() });

registerInstrumentations({
  instrumentations: [
    new DocumentLoadInstrumentation(),
    new UserInteractionInstrumentation({ eventNames: ['click', 'submit'] }),
    new FetchInstrumentation({ ignoreUrls: [/\/otlp\//] }),
  ],
});

window.coolfix = { tracer: trace.getTracer('coolfix-web'), trace, context };
