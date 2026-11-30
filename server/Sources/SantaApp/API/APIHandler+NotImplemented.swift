//
//  APIHandler+NotImplemented.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import SantaAPI

// Endpoints not built yet. Each returns `501 not_implemented` (plan S0).
// Move a function into its own file when its segment implements it.
extension APIHandler {
    func signInWithApple(_ input: Operations.SignInWithApple.Input) async throws -> Operations.SignInWithApple.Output {
        throw APIError.notImplemented
    }

    func signInWithGoogle(_ input: Operations.SignInWithGoogle.Input) async throws -> Operations.SignInWithGoogle.Output {
        throw APIError.notImplemented
    }

    func startEmailSignIn(_ input: Operations.StartEmailSignIn.Input) async throws -> Operations.StartEmailSignIn.Output {
        throw APIError.notImplemented
    }

    func verifyEmailSignIn(_ input: Operations.VerifyEmailSignIn.Input) async throws -> Operations.VerifyEmailSignIn.Output {
        throw APIError.notImplemented
    }

    func refreshTokens(_ input: Operations.RefreshTokens.Input) async throws -> Operations.RefreshTokens.Output {
        throw APIError.notImplemented
    }

    func logout(_ input: Operations.Logout.Input) async throws -> Operations.Logout.Output {
        throw APIError.notImplemented
    }

    func getMe(_ input: Operations.GetMe.Input) async throws -> Operations.GetMe.Output {
        throw APIError.notImplemented
    }

    func updateMe(_ input: Operations.UpdateMe.Input) async throws -> Operations.UpdateMe.Output {
        throw APIError.notImplemented
    }

    func deleteMe(_ input: Operations.DeleteMe.Input) async throws -> Operations.DeleteMe.Output {
        throw APIError.notImplemented
    }

    func registerDevice(_ input: Operations.RegisterDevice.Input) async throws -> Operations.RegisterDevice.Output {
        throw APIError.notImplemented
    }

    func listGroups(_ input: Operations.ListGroups.Input) async throws -> Operations.ListGroups.Output {
        throw APIError.notImplemented
    }

    func createGroup(_ input: Operations.CreateGroup.Input) async throws -> Operations.CreateGroup.Output {
        throw APIError.notImplemented
    }

    func getGroup(_ input: Operations.GetGroup.Input) async throws -> Operations.GetGroup.Output {
        throw APIError.notImplemented
    }

    func updateGroup(_ input: Operations.UpdateGroup.Input) async throws -> Operations.UpdateGroup.Output {
        throw APIError.notImplemented
    }

    func deleteGroup(_ input: Operations.DeleteGroup.Input) async throws -> Operations.DeleteGroup.Output {
        throw APIError.notImplemented
    }

    func rotateInviteCode(_ input: Operations.RotateInviteCode.Input) async throws -> Operations.RotateInviteCode.Output {
        throw APIError.notImplemented
    }

    func previewInvite(_ input: Operations.PreviewInvite.Input) async throws -> Operations.PreviewInvite.Output {
        throw APIError.notImplemented
    }

    func joinGroup(_ input: Operations.JoinGroup.Input) async throws -> Operations.JoinGroup.Output {
        throw APIError.notImplemented
    }

    func listJoinRequests(_ input: Operations.ListJoinRequests.Input) async throws -> Operations.ListJoinRequests.Output {
        throw APIError.notImplemented
    }

    func declineJoinRequest(_ input: Operations.DeclineJoinRequest.Input) async throws -> Operations.DeclineJoinRequest.Output {
        throw APIError.notImplemented
    }

    func approveJoinRequest(_ input: Operations.ApproveJoinRequest.Input) async throws -> Operations.ApproveJoinRequest.Output {
        throw APIError.notImplemented
    }

    func listMembers(_ input: Operations.ListMembers.Input) async throws -> Operations.ListMembers.Output {
        throw APIError.notImplemented
    }

    func removeMember(_ input: Operations.RemoveMember.Input) async throws -> Operations.RemoveMember.Output {
        throw APIError.notImplemented
    }

    func changeMySecretName(_ input: Operations.ChangeMySecretName.Input) async throws -> Operations.ChangeMySecretName.Output {
        throw APIError.notImplemented
    }

    func sendWishlistReminders(_ input: Operations.SendWishlistReminders.Input) async throws -> Operations.SendWishlistReminders.Output {
        throw APIError.notImplemented
    }

    func getMyWishlist(_ input: Operations.GetMyWishlist.Input) async throws -> Operations.GetMyWishlist.Output {
        throw APIError.notImplemented
    }

    func addWishlistItem(_ input: Operations.AddWishlistItem.Input) async throws -> Operations.AddWishlistItem.Output {
        throw APIError.notImplemented
    }

    func replaceWishlistItem(_ input: Operations.ReplaceWishlistItem.Input) async throws -> Operations.ReplaceWishlistItem.Output {
        throw APIError.notImplemented
    }

    func deleteWishlistItem(_ input: Operations.DeleteWishlistItem.Input) async throws -> Operations.DeleteWishlistItem.Output {
        throw APIError.notImplemented
    }

    func listExclusions(_ input: Operations.ListExclusions.Input) async throws -> Operations.ListExclusions.Output {
        throw APIError.notImplemented
    }

    func replaceExclusions(_ input: Operations.ReplaceExclusions.Input) async throws -> Operations.ReplaceExclusions.Output {
        throw APIError.notImplemented
    }

    func drawGroup(_ input: Operations.DrawGroup.Input) async throws -> Operations.DrawGroup.Output {
        throw APIError.notImplemented
    }

    func resetDraw(_ input: Operations.ResetDraw.Input) async throws -> Operations.ResetDraw.Output {
        throw APIError.notImplemented
    }

    func getMyAssignment(_ input: Operations.GetMyAssignment.Input) async throws -> Operations.GetMyAssignment.Output {
        throw APIError.notImplemented
    }
}
