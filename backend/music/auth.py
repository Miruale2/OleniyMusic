import base64
import hashlib
import hmac
import secrets
import uuid
from datetime import timedelta

from fastapi import Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from music.common import bearer, current_user, digest_token, make_app
from music.db import AuthSession, User, get_db, utcnow

app = make_app("auth")


class Credentials(BaseModel):
    email: str = Field(min_length=3, max_length=254, pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
    password: str = Field(min_length=8, max_length=128)


class Registration(Credentials):
    display_name: str = Field(min_length=1, max_length=60)


def password_hash(password, salt=None):
    salt = salt or secrets.token_bytes(16)
    result = hashlib.scrypt(password.encode(), salt=salt, n=16384, r=8, p=1, dklen=32)
    return base64.b64encode(salt + result).decode()


def password_matches(password, saved):
    try:
        raw = base64.b64decode(saved, validate=True)
        return len(raw) == 48 and hmac.compare_digest(password_hash(password, raw[:16]), saved)
    except ValueError:
        return False


DUMMY_HASH = password_hash("not-a-real-account")


def user_json(user):
    return {"id": user.id, "email": user.email, "display_name": user.display_name}


def create_session(db, user):
    token = secrets.token_urlsafe(32)
    db.execute(delete(AuthSession).where(AuthSession.expires_at <= utcnow()))
    db.add(AuthSession(digest=digest_token(token), user_id=user.id,
                       expires_at=utcnow() + timedelta(days=7)))
    db.commit()
    return {"token": token, "expires_in": 604800, "user": user_json(user)}


@app.post("/api/auth/register", status_code=201)
def register(body: Registration, db: Session = Depends(get_db)):
    name = body.display_name.strip()
    if not name:
        raise HTTPException(422, "Введите имя")
    user = User(id=str(uuid.uuid4()), email=body.email.strip().lower(), display_name=name,
                password_hash=password_hash(body.password))
    db.add(user)
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        raise HTTPException(409, "Этот email уже зарегистрирован") from None
    return create_session(db, user)


@app.post("/api/auth/login")
def login(body: Credentials, db: Session = Depends(get_db)):
    user = db.scalar(select(User).where(User.email == body.email.strip().lower()))
    valid = password_matches(body.password, user.password_hash if user else DUMMY_HASH)
    if not user or not valid:
        raise HTTPException(401, "Неверный email или пароль")
    return create_session(db, user)


@app.get("/api/auth/me")
def me(user: User = Depends(current_user)):
    return user_json(user)


@app.post("/api/auth/logout")
def logout(user: User = Depends(current_user), credentials=Depends(bearer), db: Session = Depends(get_db)):
    db.execute(delete(AuthSession).where(AuthSession.digest == digest_token(credentials.credentials)))
    db.commit()
    return {"ok": True}
