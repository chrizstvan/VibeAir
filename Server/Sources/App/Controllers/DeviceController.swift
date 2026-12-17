import Vapor
import SQLKit
import AirCore

struct RegisterRequest: Content {
    let cell: String
    let sensitive: Bool
    let apnsToken: String?
}

struct RegisterResponse: Content {
    let deviceId: UUID
    let secret: String
}

struct UpdateRequest: Content {
    let cell: String
    let sensitive: Bool
    let apnsToken: String?
}

enum DeviceController {
    static func register(_ req: Request) async throws -> Response {
        try checkAppKey(req)
        let body = try req.content.decode(RegisterRequest.self)
        let cell = try validCell(body.cell)
        let secret = [UInt8].random(count: 32).base64

        let row = try await sql(req).raw(
            """
            insert into devices (secret_hash, apns_token, h3_res7, sensitive)
            values (\(bind: hash(secret)), \(bind: body.apnsToken),
                    \(bind: cell.postgresValue), \(bind: body.sensitive))
            returning id
            """
        ).first()
        guard let id = try row?.decode(column: "id", as: UUID.self) else {
            throw Abort(.internalServerError)
        }
        return try await RegisterResponse(deviceId: id, secret: secret)
            .encodeResponse(status: .created, for: req)
    }

    static func update(_ req: Request) async throws -> HTTPStatus {
        let id = try deviceID(req)
        try await authorize(req, id: id)
        let body = try req.content.decode(UpdateRequest.self)
        let cell = try validCell(body.cell)

        try await sql(req).raw(
            """
            update devices set h3_res7 = \(bind: cell.postgresValue),
                apns_token = \(bind: body.apnsToken),
                sensitive = \(bind: body.sensitive),
                updated_at = now()
            where id = \(bind: id)
            """
        ).run()
        return .noContent
    }

    static func remove(_ req: Request) async throws -> HTTPStatus {
        let id = try deviceID(req)
        try await authorize(req, id: id)
        try await sql(req).raw("delete from devices where id = \(bind: id)").run()
        return .noContent
    }

    // MARK: - Helper

    private static func sql(_ req: Request) -> SQLDatabase { req.db as! SQLDatabase }

    private static func hash(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).hex
    }

    private static func checkAppKey(_ req: Request) throws {
        guard let expected = Environment.get("APP_KEY"),
              req.headers.first(name: "X-App-Key") == expected else {
            throw Abort(.unauthorized)
        }
    }

    private static func deviceID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("id", as: UUID.self) else { throw Abort(.badRequest) }
        return id
    }

    private static func authorize(_ req: Request, id: UUID) async throws {
        guard let token = req.headers.bearerAuthorization?.token else { throw Abort(.unauthorized) }
        let row = try await sql(req).raw("select secret_hash from devices where id = \(bind: id)").first()
        guard let stored = try row?.decode(column: "secret_hash", as: String.self),
              stored == hash(token) else {
            throw Abort(.unauthorized)
        }
    }

    private static func validCell(_ hex: String) throws -> H3Cell {
        guard let cell = H3Cell(hex: hex), cell.resolution == 7,
              let center = try? cell.center, Region().contains(center) else {
            throw Abort(.unprocessableEntity, reason: "The cell must be an H3 resolution 7 within the region.")
        }
        return cell
    }
}
