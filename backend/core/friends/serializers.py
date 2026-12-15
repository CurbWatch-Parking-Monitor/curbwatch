"""Explicit wire fields for the two apps. Never nest account or garage serializers."""

import unicodedata

from rest_framework import serializers

from .sharing import Choices

TOKEN_PATTERN = r"\A[A-Za-z0-9_-]{43}\Z"


class HandleField(serializers.RegexField):
    def __init__(self, **kwargs):
        super().__init__(r"\A@?[a-zA-Z][a-zA-Z0-9_]{2,23}\Z", **kwargs)

    def run_validation(self, data=serializers.empty):
        return super().run_validation(data).removeprefix("@").lower()


class Identity(serializers.Serializer):
    handle = HandleField()
    display_name = serializers.CharField(max_length=50, allow_blank=True, default="")

    def validate_display_name(self, value):
        if any(unicodedata.category(c) in {"Cc", "Cf", "Cs", "Zl", "Zp"} for c in value):
            raise serializers.ValidationError("Use a single line without hidden characters.")
        return value


class SocialProfile(Identity):
    allow_handle_requests = serializers.BooleanField(default=False)


class OwnProfile(serializers.Serializer):
    profile = SocialProfile(allow_null=True)


class NewLink(serializers.Serializer):
    replace_id = serializers.UUIDField(required=False)


class LinkInfo(serializers.Serializer):
    id = serializers.UUIDField()
    created_at = serializers.DateTimeField()
    expires_at = serializers.DateTimeField()


class OwnLink(serializers.Serializer):
    link = LinkInfo(allow_null=True)


class CreatedLink(LinkInfo):
    token = serializers.CharField()
    url = serializers.CharField()


class PreviewInput(serializers.Serializer):
    token = serializers.RegexField(TOKEN_PATTERN, trim_whitespace=False)


class LinkPreview(serializers.Serializer):
    owner = Identity()
    expires_at = serializers.DateTimeField()


class FriendTarget(serializers.Serializer):
    """Provide either a link token or an exact handle."""

    token = serializers.RegexField(TOKEN_PATTERN, trim_whitespace=False, required=False)
    handle = HandleField(required=False)
    sharing = Choices(required=False)

    def validate(self, attrs):
        if len(set(attrs) & {"handle", "token"}) != 1:
            raise serializers.ValidationError("Provide either a link token or an exact handle.")
        return attrs


class FriendConnection(serializers.Serializer):
    id = serializers.UUIDField()
    state = serializers.ChoiceField(choices=["sent", "received", "friends"])
    peer = Identity()
    created_at = serializers.DateTimeField()
    expires_at = serializers.DateTimeField(allow_null=True)
    accepted_at = serializers.DateTimeField(allow_null=True)
    phrase = serializers.CharField(allow_blank=True)

    def to_representation(self, row):
        sent = self.context["request"].user.pk == row.sender_id
        return super().to_representation(
            {
                "id": row.pk,
                "state": "friends" if row.accepted_at else ("sent" if sent else "received"),
                "peer": row.recipient if sent else row.sender,
                "created_at": row.created_at,
                "expires_at": row.expires_at,
                "accepted_at": row.accepted_at,
                "phrase": row.phrase,
            }
        )


class NewBlock(serializers.Serializer):
    connection_id = serializers.UUIDField()


class BlockedFriend(serializers.Serializer):
    id = serializers.UUIDField()
    target = Identity()
    created_at = serializers.DateTimeField()
