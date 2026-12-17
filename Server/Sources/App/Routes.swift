import Vapor

func routes(_ app: Application) throws {
    app.get("health") { _ in "ok" }
    app.post("devices", use: DeviceController.register)
    app.put("devices", ":id", use: DeviceController.update)
    app.delete("devices", ":id", use: DeviceController.remove)
}
