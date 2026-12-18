# frozen_string_literal: true

require 'base64'
require 'digest'
require 'tempfile'

module Api
  # Sapir fork (Approach A): open-source PDF template creation endpoint with strict SHA-256 parity.
  #
  # Accepts either a multipart PDF (`file`) or JSON (`pdf_base64` / `file_base64`), verifies the
  # PDF header, size limit, and optional `expected_sha256` against the exact received bytes, creates
  # a brand-new Template (`shared_link: false` by default), runs DocuSeal's open-source attachment
  # and AcroForm field extraction pipeline, and returns serialized template metadata + `sha256` +
  # `edit_url`.
  class TemplatesPdfController < ApiBaseController
    MAX_PDF_BYTES = 15.megabytes
    PDF_MAGIC = '%PDF-'

    def create
      authorize! :create, Template

      pdf_bytes, filename = extract_pdf_payload!
      validate_pdf_bytes!(pdf_bytes)

      actual_sha256 = Digest::SHA256.hexdigest(pdf_bytes)
      verify_expected_sha256!(actual_sha256)

      template = build_and_process_template!(pdf_bytes, filename)

      WebhookUrls.enqueue_events(template, 'template.created')
      SearchEntries.enqueue_reindex(template)

      payload = Templates::SerializeForApi.call(template).merge(
        'sha256' => actual_sha256,
        'edit_url' => Rails.application.routes.url_helpers.edit_template_url(template, **Docuseal.default_url_options)
      )

      render json: payload, status: :created
    rescue Templates::CreateAttachments::PdfEncrypted
      render json: { error: 'Encrypted or password-protected PDFs are not supported' },
             status: :unprocessable_content
    rescue ActiveRecord::RecordInvalid => e
      render json: { error: e.record.errors.full_messages.to_sentence },
             status: :unprocessable_content
    end

    private

    def extract_pdf_payload!
      uploaded = params[:file].presence || Array.wrap(params[:files]).first
      if uploaded.respond_to?(:read)
        uploaded.rewind if uploaded.respond_to?(:rewind)
        bytes = uploaded.read.to_s.b
        name = uploaded.respond_to?(:original_filename) ? uploaded.original_filename.to_s : 'document.pdf'
        return [bytes, sanitize_filename(name)]
      end

      raw_b64 = params[:pdf_base64].presence ||
                params[:file_base64].presence ||
                params.dig(:documents, 0, :file).presence
      if raw_b64.blank?
        raise Params::BaseValidator::InvalidParameterError, 'Missing PDF payload (provide file or pdf_base64)'
      end

      cleaned = raw_b64.to_s.sub(/\Adata:application\/pdf;base64,/i, '').strip
      begin
        bytes = Base64.strict_decode64(cleaned).b
      rescue ArgumentError
        begin
          bytes = Base64.decode64(cleaned).b
        rescue ArgumentError
          raise Params::BaseValidator::InvalidParameterError, 'Invalid base64 PDF payload'
        end
      end

      name = params[:file_name].presence ||
             params[:filename].presence ||
             params.dig(:documents, 0, :name).presence ||
             "#{params[:name].presence || 'document'}.pdf"

      [bytes, sanitize_filename(name)]
    end

    def validate_pdf_bytes!(bytes)
      if bytes.blank?
        raise Params::BaseValidator::InvalidParameterError, 'PDF file is empty'
      end

      if bytes.bytesize > MAX_PDF_BYTES
        raise Params::BaseValidator::InvalidParameterError, 'PDF exceeds maximum allowed size (15 MB)'
      end

      return if bytes.start_with?(PDF_MAGIC.b)

      raise Params::BaseValidator::InvalidParameterError, 'Uploaded file is not a valid PDF document'
    end

    def verify_expected_sha256!(actual_sha256)
      expected = (params[:expected_sha256].presence ||
                  params[:sha256].presence ||
                  params[:content_hash].presence)&.to_s&.strip&.downcase
      return if expected.blank?

      unless expected.match?(/\A[0-9a-f]{64}\z/)
        raise Params::BaseValidator::InvalidParameterError, 'expected_sha256 must be a 64-character hex SHA-256 digest'
      end

      return if ActiveSupport::SecurityUtils.secure_compare(actual_sha256, expected)

      raise Params::BaseValidator::InvalidParameterError,
            "SHA-256 mismatch: expected #{expected}, received #{actual_sha256}"
    end

    def build_and_process_template!(pdf_bytes, filename)
      extract_fields = !params[:extract_fields].in?([false, 'false', '0', 0])
      shared_link = params[:shared_link].in?([true, 'true', '1', 1])
      require_extracted = params[:require_extracted_fields].in?([true, 'true', '1', 1])

      tempfile = Tempfile.new(['sapir-template', '.pdf'])
      tempfile.binmode
      tempfile.write(pdf_bytes)
      tempfile.rewind

      uploaded_file = ActionDispatch::Http::UploadedFile.new(
        tempfile:,
        filename:,
        type: 'application/pdf'
      )

      template = Template.new(
        account: current_account,
        author: current_user,
        folder: TemplateFolders.find_or_create_by_name(current_user, params[:folder_name].presence || 'Default'),
        name: params[:name].presence || File.basename(filename, '.*'),
        external_id: params[:external_id].presence
      )
      template.shared_link = shared_link if template.respond_to?(:shared_link=)

      Templates.maybe_assign_access(template) if Templates.respond_to?(:maybe_assign_access)
      template.save!

      begin
        documents, = Templates::CreateAttachments.call(template, { files: [uploaded_file] }, extract_fields:)
        schema = documents.map { |doc| { attachment_uuid: doc.uuid, name: FilenameUtils.basename(doc.blob[:filename]) } }

        if extract_fields && template.fields.blank?
          template.fields = Templates::ProcessDocument.normalize_attachment_fields(template, documents)
          template.fields.each { |f| f['required'] = true } if require_extracted
        end

        template.update!(schema:)
      rescue StandardError
        template.destroy if template.persisted?
        raise
      end

      template
    ensure
      tempfile&.close
      tempfile&.unlink
    end

    def sanitize_filename(name)
      base = File.basename(name.to_s.strip)
      base = 'document.pdf' if base.blank?
      base.end_with?('.pdf') ? base : "#{base}.pdf"
    end
  end
end
