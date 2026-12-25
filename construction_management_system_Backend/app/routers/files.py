from fastapi import APIRouter, Depends, Form, HTTPException, Query, Request, Response, UploadFile
from fastapi.responses import FileResponse, RedirectResponse
from pydantic import BaseModel, Field
from sqlalchemy import or_
from sqlalchemy.orm import Session, joinedload
from typing import List, Optional
from urllib.parse import quote
import os

from app.database import get_db
from app.common_photo import COMMON_TASK_SUBDIR, INSPECTION_SUBDIR
from app.models import File as DBFile, FileLink, Project
from app.schemas import CurrentUser, FileOut
from app.file_service import (
    save_upload_file, create_thumbnail, delete_file,
    UPLOAD_DIR, THUMBNAIL_DIR
)
from app.file_tokens import clamp_ttl, create_download_token, decode_download_token
from app.file_categories import (
    FILE_CATEGORIES,
    infer_category,
    normalise as normalise_category,
)
from app.routers.auth import project_for_user, require_site_manager
from app import storage_service
from app.storage_service import StorageError

router = APIRouter(tags=["📁 File Management"])

# Documents must not share the evidence-photo bucket: that bucket can safely
# restrict uploads to images, while project documents need PDFs, office files
# and text checklists. The bucket is private; reads still use signed URLs.
FILE_STORAGE_BUCKET = os.getenv("SUPABASE_FILE_BUCKET", "buildsmart-files")
COMMON_TASK_EVIDENCE_LINK = "common_task_instance"


class FileUpdateRequest(BaseModel):
    """Body of ``PUT /files/{id}``, with ``file_category`` left as a raw string.

    ``schemas.FileUpdate`` runs ``file_category`` through ``normalise`` in a
    Pydantic validator, which rejects an unknown value with a generic 422
    before the handler is ever entered. This endpoint owns the drawer rule and
    has to report a 400 that names the four allowed categories, so the raw
    string is carried here and validated in the handler instead.
    """

    original_name: Optional[str] = Field(None, max_length=500)
    file_category: Optional[str] = None
    project_id: Optional[int] = None


def _file_for_manager(
    db: Session, file_id: int, user: CurrentUser
) -> DBFile:
    """Return a file only when it belongs to the caller's manager scope."""
    file = db.query(DBFile).options(joinedload(DBFile.project)).filter(
        DBFile.file_id == file_id
    ).first()
    if not file:
        raise HTTPException(status_code=404, detail="File not found")
    if file.project_id is not None:
        project_for_user(db, user, file.project_id, manager_only=True)
    elif file.uploaded_by != user.id:
        raise HTTPException(status_code=403, detail="You do not have access to this file")
    return file

def _storage_keys(file: DBFile) -> list[str]:
    """Return compatible bucket keys for a legacy or current file record."""
    raw = (file.file_path or "").replace("\\", "/").lstrip("./")
    keys = [raw]
    if raw.startswith("uploads/"):
        keys.append(raw[len("uploads/"):])
    return [key for index, key in enumerate(keys) if key and key not in keys[:index]]


def _file_source(file: DBFile) -> tuple[str, str]:
    """Resolve a file from the local development disk or Supabase Storage."""
    if file.file_path and os.path.isfile(file.file_path):
        return "local", file.file_path
    for key in _storage_keys(file):
        # Daily job evidence remains in the private photo bucket.  File rows
        # catalogue it for the manager; they do not copy it into the document
        # bucket, which avoids a second durable copy of the same site photo.
        if key.startswith(COMMON_TASK_SUBDIR + "/"):
            try:
                return storage_service.open_source(key, root_subdir=COMMON_TASK_SUBDIR)
            except StorageError:
                continue
        if key.startswith(INSPECTION_SUBDIR + "/"):
            try:
                return storage_service.open_source(key, root_subdir=INSPECTION_SUBDIR)
            except StorageError:
                continue
        try:
            return storage_service.open_source(key, bucket=FILE_STORAGE_BUCKET)
        except StorageError:
            continue
    raise HTTPException(status_code=404, detail="File content is unavailable")


def _is_common_task_evidence(db: Session, file_id: int) -> bool:
    return bool(
        db.query(FileLink.link_id)
        .filter(
            FileLink.file_id == file_id,
            FileLink.entity_type == COMMON_TASK_EVIDENCE_LINK,
        )
        .first()
    )


def _file_response(file: DBFile):
    source_type, source = _file_source(file)
    if source_type == "local":
        return FileResponse(
            path=source,
            filename=file.original_name,
            media_type=file.mime_type,
        )
    # The signed Supabase URL is short-lived. Redirecting prevents Render's
    # ephemeral process from proxying large documents and supports previews.
    return RedirectResponse(url=source, status_code=307)


@router.post("/files/upload", response_model=FileOut)
async def upload_file(
    file: UploadFile,
    file_category: Optional[str] = None,
    project_id: Optional[int] = None,
    form_file_category: Optional[str] = Form(None, alias="file_category"),
    form_project_id: Optional[int] = Form(None, alias="project_id"),
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    # The mobile/web clients send these alongside the file as multipart form
    # fields; older integrations may supply the same names in the query string.
    # Never silently choose between contradictory destinations.
    if project_id is not None and form_project_id is not None and project_id != form_project_id:
        raise HTTPException(status_code=400, detail="Conflicting project IDs")
    if file_category is not None and form_file_category is not None:
        try:
            if normalise_category(file_category) != normalise_category(form_file_category):
                raise HTTPException(status_code=400, detail="Conflicting file categories")
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc))
    project_id = project_id if project_id is not None else form_project_id
    file_category = file_category if file_category is not None else form_file_category
    if project_id is not None:
        project_for_user(db, current_user, project_id, manager_only=True)
    # The Files tab has exactly four drawers. An explicit value must be one of
    # them (legacy aliases are folded in); when the client sends nothing, guess
    # from the MIME type and file name rather than inventing a fifth drawer.
    try:
        category = normalise_category(file_category)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc))

    file_path, stored_name, file_size, mime_type = await save_upload_file(file)
    thumbnail_path = create_thumbnail(file_path, stored_name, mime_type)

    if not category:
        # Only guess once the real MIME type is known, so a photo without an
        # extension still lands in Daily Site Photo.
        category = infer_category(file.filename, mime_type)

    # Render's disk is temporary. Retain the short-lived local copy for the
    # thumbnail helper, but make Supabase Storage the durable source of truth.
    with open(file_path, "rb") as uploaded_file:
        content = uploaded_file.read()
    object_key = "files/" + file_path.replace("\\", "/").split("/", 1)[-1]
    stored_path = storage_service.save_object(
        object_key, content, content_type=mime_type, bucket=FILE_STORAGE_BUCKET
    )

    db_file = DBFile(
        original_name=file.filename or "unknown",
        stored_name=stored_name,
        file_path=stored_path,
        file_size=file_size,
        mime_type=mime_type,
        file_category=category,
        thumbnail_path=thumbnail_path,
        uploaded_by=current_user.id,
        project_id=project_id
    )

    db.add(db_file)
    db.commit()
    db.refresh(db_file)
    return db_file


@router.get("/files", response_model=List[FileOut])
def list_files(
    response: Response,
    project_id: Optional[int] = None,
    file_category: Optional[str] = None,
    limit: Optional[int] = Query(
        default=None, ge=1, le=500,
        description="Page size. Omit to keep returning every matching file.",
    ),
    offset: int = Query(default=0, ge=0, description="Rows to skip before paging."),
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    query = db.query(DBFile).options(
        joinedload(DBFile.uploader),
        joinedload(DBFile.project)
    )

    if project_id:
        project_for_user(db, current_user, project_id, manager_only=True)
        query = query.filter(DBFile.project_id == project_id)
    else:
        query = query.outerjoin(Project).filter(or_(
            Project.manager_id == current_user.id,
            (DBFile.project_id.is_(None)) & (DBFile.uploaded_by == current_user.id),
        ))
    if file_category:
        try:
            wanted = normalise_category(file_category)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc))
        if wanted:
            query = query.filter(DBFile.file_category == wanted)

    # The total is exposed as a header instead of changing the response body, so
    # the current clients keep working while a caller that pages can size itself.
    response.headers["X-Total-Count"] = str(query.order_by(None).count())

    query = query.order_by(DBFile.created_at.desc())
    if offset:
        query = query.offset(offset)
    if limit is not None:
        query = query.limit(limit)
    return query.all()


@router.get("/files/{file_id}/download")
def download_file(
    file_id: int,
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    file = _file_for_manager(db, file_id, current_user)
    return _file_response(file)


def _get_downloadable_file(db: Session, file_id: int) -> DBFile:
    """Fetch a file row whose local or Supabase object can be opened."""
    file = db.query(DBFile).filter(DBFile.file_id == file_id).first()
    if not file:
        raise HTTPException(status_code=404, detail="File not found")
    _file_source(file)
    return file


@router.get("/files/{file_id}/download-link")
def create_file_download_link(
    file_id: int,
    request: Request,
    ttl: int = Query(default=300, ge=30, le=3600),
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    """Return a short-lived, file-scoped URL the client can fetch without headers.

    Chosen over "attach the Authorization header on every platform" because the
    two broken call sites live outside Dio: Flutter Web download navigation and
    ``Image.network`` previews. Both can only carry a URL, so the credential has
    to be in the URL itself. The token is scoped to one file and expires in
    ``ttl`` seconds (default 5 minutes), which keeps the exposure window small.

    Auth is the same ``cu`` dependency as ``/download``: minting a link grants
    exactly the access the caller already had, so no privilege is widened.
    """
    file = _file_for_manager(db, file_id, current_user)
    _file_source(file)
    token = create_download_token(file.file_id, ttl)
    path = f"/api/files/download?token={quote(token)}"
    # Absolute URL derived from the request so the client does not have to guess
    # the host (and so a Render deployment behind a proxy still yields https).
    return {
        "file_id": file.file_id,
        "filename": file.original_name,
        "mime_type": file.mime_type,
        "download_url": str(request.base_url).rstrip("/") + path,
        "path": path,
        "expires_in": clamp_ttl(ttl),
    }


@router.get("/files/download")
def download_file_with_token(
    token: str = Query(...),
    db: Session = Depends(get_db)
):
    """Serve a file for a valid signed link (no Authorization header needed).

    This is the only unauthenticated read path in the router: authorisation is
    delegated to the signed token, which encodes a single ``file_id`` and a
    short expiry, so it cannot be widened into a general-purpose credential.
    """
    file_id = decode_download_token(token)
    file = _get_downloadable_file(db, file_id)
    return _file_response(file)


@router.put("/files/{file_id}", response_model=FileOut)
def update_file(
    file_id: int,
    file_update: FileUpdateRequest,
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    file = _file_for_manager(db, file_id, current_user)
    if _is_common_task_evidence(db, file.file_id):
        raise HTTPException(
            status_code=409,
            detail="Daily task evidence is managed from the completed task",
        )

    if file_update.original_name is not None:
        file.original_name = file_update.original_name
    if file_update.file_category is not None:
        # Same gate as the upload path: normalise first, then insist the value
        # is one of the four drawers. A typo must not create a fifth folder,
        # and a legacy value ("photos", "attachment") is redirected rather than
        # stored verbatim. An empty string stays a no-op, as before.
        category: Optional[str] = None
        if file_update.file_category.strip():
            try:
                category = normalise_category(file_update.file_category)
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=str(exc))
            if category is None:
                raise HTTPException(
                    status_code=400,
                    detail="file_category must be one of: " + ", ".join(FILE_CATEGORIES),
                )
        if category is not None:
            file.file_category = category
    if file_update.project_id is not None:
        if file_update.project_id:
            project_for_user(
                db, current_user, file_update.project_id, manager_only=True
            )
        file.project_id = file_update.project_id

    db.commit()
    db.refresh(file)
    return file


@router.delete("/files/{file_id}")
def delete_file_endpoint(
    file_id: int,
    db: Session = Depends(get_db),
    current_user: CurrentUser = Depends(require_site_manager)
):
    file = _file_for_manager(db, file_id, current_user)
    if _is_common_task_evidence(db, file.file_id):
        raise HTTPException(
            status_code=409,
            detail="Daily task evidence cannot be deleted from Files",
        )

    # Remove the local-development copy and the durable Storage object.
    delete_file(file.file_path, file.thumbnail_path)
    for key in _storage_keys(file):
        storage_service.delete_object(key, bucket=FILE_STORAGE_BUCKET)
    db.delete(file)
    db.commit()
    return {"status": "ok", "message": "File deleted successfully"}



