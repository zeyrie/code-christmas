//
//  GroupResponses.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import SantaAPI

/// Turns stored groups, members and items into API responses, applying the visibility rules
/// of spec §5.6 in one place.
enum GroupResponses {
    /// A group as `member` sees it. `mySecretName` only in secret-names groups, and only the
    /// caller's own; the organizer's `hasWishlist` only in plain groups.
    static func group(_ view: GroupForMember) -> Components.Schemas.Group {
        let group = view.group
        return Components.Schemas.Group(
            id: group.id.wire,
            name: group.name,
            description: group.description,
            budget: budget(group),
            exchangeDate: group.exchangeDate,
            secretNames: group.secretNames,
            mySecretName: group.secretNames ? view.mySecretName : nil,
            state: group.state == .open ? .open : .drawn,
            myRole: role(view.myRole),
            organizer: Components.Schemas.Member(
                userId: group.organizerID.wire,
                displayName: view.organizerName,
                role: .organizer,
                hasWishlist: group.secretNames ? nil : view.organizerHasWishlist
            ),
            memberCount: view.memberCount,
            inviteCode: group.inviteCode,
            createdAt: group.createdAt,
            drawnAt: group.drawnAt
        )
    }

    static func budget(_ group: StoredGroup) -> Components.Schemas.Budget? {
        guard let amount = group.budgetAmountMinor, let currency = group.budgetCurrency else { return nil }
        return Components.Schemas.Budget(amountMinor: amount, currency: currency)
    }

    static func role(_ role: MemberRole) -> Components.Schemas.MemberRole {
        role == .organizer ? .organizer : .member
    }

    /// The member list: real names only, never secret names; `hasWishlist` only in plain groups.
    static func members(_ members: [ListedMember], secretNames: Bool) -> Components.Schemas.MemberList {
        Components.Schemas.MemberList(members: members.map { member in
            Components.Schemas.Member(
                userId: member.userID.wire,
                displayName: member.displayName,
                role: role(member.role),
                hasWishlist: secretNames ? nil : member.hasWishlist
            )
        })
    }

    static func item(_ item: StoredWishlistItem) -> Components.Schemas.WishlistItem {
        Components.Schemas.WishlistItem(
            id: item.id.wire, title: item.title, url: item.url, note: item.note,
            createdAt: item.createdAt, updatedAt: item.updatedAt
        )
    }
}
