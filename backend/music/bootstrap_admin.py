"""Explicit offline bootstrap; no first-registration-is-admin or public endpoint."""
import argparse
import uuid
from sqlalchemy import select
from music.db import AccessAudit, RoleAssignment, Session, User


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("email", help="Existing registered account")
    args = parser.parse_args()
    with Session.begin() as db:
        user = db.scalar(select(User).where(User.email == args.email.strip().lower()))
        if user is None:
            parser.error("Register the account first")
        if db.get(RoleAssignment, (user.id, "admin")) is None:
            db.add(RoleAssignment(user_id=user.id, role="admin"))
            db.add(AccessAudit(id=str(uuid.uuid4()), actor_id=user.id,
                               action="admin.bootstrap", target=user.id))
    print("Administrator role assigned to the existing account.")


if __name__ == "__main__":
    main()
