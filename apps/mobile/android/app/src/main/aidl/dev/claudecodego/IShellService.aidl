package dev.claudecodego;
interface IShellService {
    String identity() = 1;
    String execute(String command, int timeoutMs, int maxBytes) = 2;
    void destroy() = 16777114;
}
