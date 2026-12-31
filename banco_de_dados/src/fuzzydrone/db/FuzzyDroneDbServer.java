package fuzzydrone.db;

import ab.db.DatabaseController;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.sql.SQLException;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class FuzzyDroneDbServer {

    private static final String TABLE_TELEMETRIA = "telemetria_voo";
    private static final String[] COLS_TELEMETRIA = {
        "timestamp_ms", "lat", "lon", "alt",
        "roll", "pitch", "yaw",
        "vx", "vy", "vz", "airspeed", "fonte"
    };

    private static final String TABLE_COMANDOS = "comandos_atuadores";
    private static final String[] COLS_COMANDOS = {
        "timestamp_ms", "thrust", "elevon_esq", "elevon_dir", "leme", "override_manual"
    };

    private static final String TABLE_MISSAO = "missao_orbita";
    private static final String[] COLS_MISSAO = {
        "timestamp_ms", "centro_lat", "centro_lon", "raio_m", "alt_alvo_m", "sentido"
    };

    private static final Pattern JSON_KV = Pattern.compile(
        "\"([^\"]+)\"\\s*:\\s*(?:\"([^\"]*)\"|(-?\\d+(?:\\.\\d+)?(?:[eE][+-]?\\d+)?|true|false|null))"
    );

    private final DatabaseController db;
    private final Object dbLock = new Object();
    private volatile Map<String, String> ultimaTelemetria = null;
    private volatile Map<String, String> missaoAtual = null;

    public FuzzyDroneDbServer() throws SQLException {
        this.db = new DatabaseController();
        ensureTables();
        preloadCaches();
    }

    private void ensureTables() {
        synchronized (dbLock) {
            Set<String> existing = new HashSet<>();
            String[] names = db.getTablesNames();
            if (names != null) {
                existing.addAll(Arrays.asList(names));
            }
            if (!existing.contains(TABLE_TELEMETRIA)) {
                db.createTable(TABLE_TELEMETRIA, COLS_TELEMETRIA);
            }
            if (!existing.contains(TABLE_COMANDOS)) {
                db.createTable(TABLE_COMANDOS, COLS_COMANDOS);
            }
            if (!existing.contains(TABLE_MISSAO)) {
                db.createTable(TABLE_MISSAO, COLS_MISSAO);
            }
        }
    }

    private void preloadCaches() {
        synchronized (dbLock) {
            ultimaTelemetria = readLastRowAsMap(TABLE_TELEMETRIA, COLS_TELEMETRIA);
            missaoAtual = readLastRowAsMap(TABLE_MISSAO, COLS_MISSAO);
        }
    }

    private Map<String, String> readLastRowAsMap(String tableName, String[] fallbackCols) {
        String[][] matrix = db.getValuesMatrix(tableName);
        if (matrix == null || matrix.length == 0) {
            return null;
        }
        String[] cols = db.getTableColumns(tableName);
        if (cols == null || cols.length == 0) {
            cols = fallbackCols;
        }
        String[] lastRow = matrix[matrix.length - 1];
        Map<String, String> map = new LinkedHashMap<>();
        for (int i = 0; i < cols.length && i < lastRow.length; i++) {
            map.put(cols[i], lastRow[i] == null ? "" : lastRow[i]);
        }
        return map;
    }

    public void close() {
        synchronized (dbLock) {
            db.close();
        }
    }

    private void handleHealth(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "GET")) return;
        String[] tables;
        synchronized (dbLock) {
            tables = db.getTablesNames();
        }
        StringBuilder sb = new StringBuilder();
        sb.append("{\"status\":\"ok\",\"database\":\"database.sqlite\",\"tables\":[");
        if (tables != null) {
            for (int i = 0; i < tables.length; i++) {
                if (i > 0) sb.append(",");
                sb.append("\"").append(escapeJson(tables[i])).append("\"");
            }
        }
        sb.append("],\"has_telemetry\":").append(ultimaTelemetria != null);
        sb.append(",\"has_mission\":").append(missaoAtual != null).append("}");
        sendJson(ex, 200, sb.toString());
    }

    private void handlePostTelemetria(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "POST")) return;
        Map<String, String> payload = parseFlatJson(readBody(ex));
        String nowMs = String.valueOf(System.currentTimeMillis());

        String[] vals = new String[] {
            payload.getOrDefault("timestamp_ms", nowMs),
            payload.getOrDefault("lat", "0.0"),
            payload.getOrDefault("lon", "0.0"),
            payload.getOrDefault("alt", "0.0"),
            payload.getOrDefault("roll", "0.0"),
            payload.getOrDefault("pitch", "0.0"),
            payload.getOrDefault("yaw", "0.0"),
            payload.getOrDefault("vx", "0.0"),
            payload.getOrDefault("vy", "0.0"),
            payload.getOrDefault("vz", "0.0"),
            payload.getOrDefault("airspeed", "0.0"),
            payload.getOrDefault("fonte", "gazebo")
        };

        Map<String, String> rowMap = new LinkedHashMap<>();
        for (int i = 0; i < COLS_TELEMETRIA.length; i++) {
            rowMap.put(COLS_TELEMETRIA[i], vals[i]);
        }

        synchronized (dbLock) {
            db.insertRow(TABLE_TELEMETRIA, COLS_TELEMETRIA, vals);
            ultimaTelemetria = rowMap;
        }
        sendJson(ex, 200, "{\"ok\":true,\"table\":\"telemetria_voo\",\"timestamp_ms\":" + vals[0] + "}");
    }

    private void handleGetUltimaTelemetria(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "GET")) return;
        Map<String, String> snap = ultimaTelemetria;
        if (snap == null) {
            sendJson(ex, 404, "{\"ok\":false,\"error\":\"no_telemetry_yet\"}");
            return;
        }
        sendJson(ex, 200, mapToJson(snap));
    }

    private void handleGetRecentesTelemetria(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "GET")) return;
        int limit = parseQueryInt(ex.getRequestURI().getQuery(), "limit", 20);
        if (limit < 1) limit = 1;
        if (limit > 500) limit = 500;

        String[][] matrix;
        String[] cols;
        synchronized (dbLock) {
            matrix = db.getValuesMatrix(TABLE_TELEMETRIA);
            cols = db.getTableColumns(TABLE_TELEMETRIA);
        }

        StringBuilder sb = new StringBuilder("[");
        if (matrix != null && matrix.length > 0) {
            int start = Math.max(0, matrix.length - limit);
            boolean first = true;
            for (int r = start; r < matrix.length; r++) {
                if (!first) sb.append(",");
                first = false;
                Map<String, String> m = new LinkedHashMap<>();
                for (int c = 0; c < cols.length && c < matrix[r].length; c++) {
                    m.put(cols[c], matrix[r][c] == null ? "" : matrix[r][c]);
                }
                sb.append(mapToJson(m));
            }
        }
        sb.append("]");
        sendJson(ex, 200, sb.toString());
    }

    private void handlePostComandos(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "POST")) return;
        Map<String, String> payload = parseFlatJson(readBody(ex));
        String nowMs = String.valueOf(System.currentTimeMillis());

        String[] vals = new String[] {
            payload.getOrDefault("timestamp_ms", nowMs),
            payload.getOrDefault("thrust", "0.0"),
            payload.getOrDefault("elevon_esq", "0.0"),
            payload.getOrDefault("elevon_dir", "0.0"),
            payload.getOrDefault("leme", "0.0"),
            payload.getOrDefault("override_manual", "0")
        };

        synchronized (dbLock) {
            db.insertRow(TABLE_COMANDOS, COLS_COMANDOS, vals);
        }
        sendJson(ex, 200, "{\"ok\":true,\"table\":\"comandos_atuadores\",\"timestamp_ms\":" + vals[0] + "}");
    }

    private void handlePostMissao(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "POST")) return;
        Map<String, String> payload = parseFlatJson(readBody(ex));
        String nowMs = String.valueOf(System.currentTimeMillis());

        String[] vals = new String[] {
            payload.getOrDefault("timestamp_ms", nowMs),
            payload.getOrDefault("centro_lat", "-22.4126"),
            payload.getOrDefault("centro_lon", "-45.4496"),
            payload.getOrDefault("raio_m", "80.0"),
            payload.getOrDefault("alt_alvo_m", "40.0"),
            payload.getOrDefault("sentido", "CW")
        };

        Map<String, String> rowMap = new LinkedHashMap<>();
        for (int i = 0; i < COLS_MISSAO.length; i++) {
            rowMap.put(COLS_MISSAO[i], vals[i]);
        }

        synchronized (dbLock) {
            db.insertRow(TABLE_MISSAO, COLS_MISSAO, vals);
            missaoAtual = rowMap;
        }
        sendJson(ex, 200, "{\"ok\":true,\"table\":\"missao_orbita\",\"timestamp_ms\":" + vals[0] + "}");
    }

    private void handleGetMissaoAtual(HttpExchange ex) throws IOException {
        if (!handleCorsAndMethod(ex, "GET")) return;
        Map<String, String> snap = missaoAtual;
        if (snap == null) {
            sendJson(ex, 404, "{\"ok\":false,\"error\":\"no_mission_yet\"}");
            return;
        }
        sendJson(ex, 200, mapToJson(snap));
    }

    private boolean handleCorsAndMethod(HttpExchange ex, String expectedMethod) throws IOException {
        ex.getResponseHeaders().set("Access-Control-Allow-Origin", "*");
        ex.getResponseHeaders().set("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
        ex.getResponseHeaders().set("Access-Control-Allow-Headers", "Content-Type");
        if ("OPTIONS".equalsIgnoreCase(ex.getRequestMethod())) {
            ex.sendResponseHeaders(204, -1);
            ex.close();
            return false;
        }
        if (!expectedMethod.equalsIgnoreCase(ex.getRequestMethod())) {
            sendJson(ex, 405, "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return false;
        }
        return true;
    }

    private String readBody(HttpExchange ex) throws IOException {
        try (InputStream is = ex.getRequestBody()) {
            return new String(is.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    private void sendJson(HttpExchange ex, int status, String json) throws IOException {
        byte[] bytes = json.getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().set("Content-Type", "application/json; charset=utf-8");
        ex.sendResponseHeaders(status, bytes.length);
        try (OutputStream os = ex.getResponseBody()) {
            os.write(bytes);
        }
    }

    private static Map<String, String> parseFlatJson(String json) {
        Map<String, String> map = new LinkedHashMap<>();
        if (json == null || json.isEmpty()) return map;
        Matcher m = JSON_KV.matcher(json);
        while (m.find()) {
            String key = m.group(1);
            String val = m.group(2) != null ? m.group(2) : m.group(3);
            map.put(key, val);
        }
        return map;
    }

    private static int parseQueryInt(String query, String key, int defaultVal) {
        if (query == null || query.isEmpty()) return defaultVal;
        for (String pair : query.split("&")) {
            String[] kv = pair.split("=", 2);
            if (kv.length == 2 && key.equals(kv[0])) {
                try {
                    return Integer.parseInt(kv[1]);
                } catch (NumberFormatException ignored) {
                    return defaultVal;
                }
            }
        }
        return defaultVal;
    }

    private static String mapToJson(Map<String, String> map) {
        StringBuilder sb = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, String> e : map.entrySet()) {
            if (!first) sb.append(",");
            first = false;
            sb.append("\"").append(escapeJson(e.getKey())).append("\":");
            String v = e.getValue();
            if (v != null && v.matches("-?\\d+(\\.\\d+)?([eE][+-]?\\d+)?")) {
                sb.append(v);
            } else {
                sb.append("\"").append(escapeJson(v == null ? "" : v)).append("\"");
            }
        }
        sb.append("}");
        return sb.toString();
    }

    private static String escapeJson(String s) {
        return s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n").replace("\r", "");
    }

    public static void main(String[] args) throws Exception {
        int port = 8081;
        if (args.length > 0) {
            port = Integer.parseInt(args[0]);
        }

        FuzzyDroneDbServer app = new FuzzyDroneDbServer();
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", port), 0);

        server.createContext("/health", app::handleHealth);
        server.createContext("/telemetria", app::handlePostTelemetria);
        server.createContext("/telemetria/ultimo", app::handleGetUltimaTelemetria);
        server.createContext("/telemetria/recentes", app::handleGetRecentesTelemetria);
        server.createContext("/comandos", app::handlePostComandos);
        server.createContext("/missao", app::handlePostMissao);
        server.createContext("/missao/atual", app::handleGetMissaoAtual);

        server.setExecutor(Executors.newFixedThreadPool(4));

        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            server.stop(0);
            app.close();
        }));

        server.start();
        System.out.println("[FuzzyDroneDbServer] Listening on 127.0.0.1:" + port + " (using ab.db.DatabaseController)");
    }
}