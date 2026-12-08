"""Production runtime settings must fail closed for auth and browser access."""

import pytest

from app.database import Settings, validate_production_settings


def test_development_defaults_remain_usable_locally():
    validate_production_settings(Settings(APP_ENV="development"))


@pytest.mark.parametrize(
    "secret, origins",
    [
        ("fyp-construction-2026-final-key", "https://app.example.com"),
        ("x" * 40, "*"),
        ("x" * 40, ""),
    ],
)
def test_production_rejects_default_secret_or_open_cors(secret, origins):
    with pytest.raises(RuntimeError):
        validate_production_settings(
            Settings(
                APP_ENV="production",
                SECRET_KEY=secret,
                CORS_ALLOWED_ORIGINS=origins,
            )
        )


def test_production_accepts_strong_secret_and_explicit_origins():
    config = Settings(
        APP_ENV="production",
        SECRET_KEY="x" * 40,
        CORS_ALLOWED_ORIGINS="https://app.example.com, https://staff.example.com/",
    )
    validate_production_settings(config)
    assert config.cors_origins == [
        "https://app.example.com",
        "https://staff.example.com",
    ]
