//
//  VoiceIntentClassifierTests.swift
//  HeyMateTests
//
//  The replies below are verbatim output from the real model, including the
//  code fences and the trailing prose it sometimes adds. Parsing them is the
//  whole job — a classifier that cannot read its own answer routes nothing.
//

import Foundation
import Testing
@testable import HeyMate

struct VoiceIntentDecisionParsingTests {

    @Test func fencedJSONIsRead() {
        let reply = """
        ```json
        {"route":"agent","task":"clean up downloads folder"}
        ```
        """
        #expect(
            VoiceIntentClassifier.decision(fromModelReply: reply)
                == VoiceIntentDecision(route: .agent, task: "clean up downloads folder")
        )
    }

    /// Observed: the model answers correctly and then keeps talking.
    @Test func trailingProseAfterTheJSONIsIgnored() {
        let reply = """
        ```json
        {"route":"talk","task":""}
        ```

        No error shown. Paste error message or screenshot.
        """
        #expect(VoiceIntentClassifier.decision(fromModelReply: reply) == .talk)
    }

    /// The request prefills the assistant turn with `{`, so what comes back is
    /// the rest of the object.
    @Test func aPrefilledReplyIsReassembled() {
        let reply = #""route":"agent","task":"organise desktop by file type"}"#
        #expect(
            VoiceIntentClassifier.decision(fromPrefilledReply: reply)
                == VoiceIntentDecision(route: .agent, task: "organise desktop by file type")
        )
    }

    /// This is what the model used to return for "draft the reply to Sam" —
    /// it answered instead of routing. Nil sends the caller to the offline
    /// fallback, which is right; guessing a route would not be.
    @Test func aProseOnlyReplyDecidesNothing() {
        let reply = "I don't have the context of Sam's message. Share the email you want to reply to."
        #expect(VoiceIntentClassifier.decision(fromModelReply: reply) == nil)
    }

    /// Spawning an agent with an empty prompt fails the job; falling back to
    /// Talk does not.
    @Test func anAgentRouteWithNoTaskIsRefused() {
        #expect(VoiceIntentClassifier.decision(fromModelReply: #"{"route":"agent","task":""}"#) == nil)
    }

    @Test func anUnknownRouteIsRefused() {
        #expect(VoiceIntentClassifier.decision(fromModelReply: #"{"route":"compute","task":"x"}"#) == nil)
    }

    @Test func onlyTheAgentRouteCarriesATask() {
        #expect(VoiceIntentClassifier.decision(fromModelReply: #"{"route":"talk","task":"stray"}"#) == .talk)
    }

    /// A brace inside the task must not close the object early.
    @Test func bracesInsideStringsDoNotTruncate() {
        let reply = #"{"route":"agent","task":"fix the {mustache} template"}"#
        #expect(
            VoiceIntentClassifier.decision(fromModelReply: reply)
                == VoiceIntentDecision(route: .agent, task: "fix the {mustache} template")
        )
    }

    @Test func replyTextIsPulledOutOfTheMessagesResponse() {
        let responseJSON = #"{"content":[{"type":"text","text":"{\"route\":\"talk\",\"task\":\"\"}"}]}"#
        let text = VoiceIntentClassifier.replyText(fromResponseData: Data(responseJSON.utf8))
        #expect(text == #"{"route":"talk","task":""}"#)
    }
}

struct VoiceIntentRequestTests {

    /// Haiku 5.5 rejects a prefill, so the request ends on the user turn and
    /// a JSON schema keeps the reply to the object. Thinking stays off: this
    /// runs while the user waits.
    @Test func claudeGetsASchemaNotAPrefillAndThinkingIsOff() {
        let body = VoiceIntentClassifier.requestBody(for: "clean up my downloads folder")
        let messages = body["messages"] as? [[String: String]]
        #expect(JSONSerialization.isValidJSONObject(body))
        #expect(messages?.count == 1)
        #expect(messages?.last?["role"] == "user")
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        let format = (body["output_config"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "json_schema")
        let schema = format?["schema"] as? [String: Any]
        #expect(schema?["additionalProperties"] as? Bool == false)
    }

    /// A non-Claude model behind an Anthropic-format proxy may not know
    /// `thinking` or `output_config`, so it keeps the prefilled brace.
    @Test func aNonClaudeModelKeepsThePrefill() {
        let body = VoiceIntentClassifier.messagesRequestBody(
            model: "local-llama", maxTokens: 200, system: "s", userText: "u",
            schema: VoiceIntentClassifier.decisionSchema
        )
        let messages = body["messages"] as? [[String: String]]
        #expect(messages?.last?["role"] == "assistant")
        #expect(messages?.last?["content"] == "{")
        #expect(body["thinking"] == nil)
        #expect(body["output_config"] == nil)
    }

    @Test func aWholeObjectAndAPrefilledTailBothParse() {
        #expect(VoiceIntentClassifier.decision(fromClassifierReply: #"{"route":"local","task":""}"#)?.route == .local)
        #expect(VoiceIntentClassifier.decision(fromClassifierReply: #""route":"talk","task":""}"#)?.route == .talk)
    }

    @Test func aRefusalIsNotAnAnswer() {
        let data = Data(#"{"stop_reason":"refusal","content":[{"type":"text","text":"{\"route\":\"talk\",\"task\":\"\"}"}]}"#.utf8)
        #expect(VoiceIntentClassifier.replyText(fromResponseData: data) == nil)
    }

    /// This runs while the user waits, so it must stay on the small model.
    @Test func theRequestStaysSmall() {
        let body = VoiceIntentClassifier.requestBody(for: "x")
        #expect((body["model"] as? String)?.contains("haiku") == true)
        #expect((body["max_tokens"] as? Int) == 200)
    }

    /// Without this the model answers the sentence rather than routing it —
    /// observed on every under-specified phrasing.
    @Test func thePromptForbidsAnsweringAndAskingForClarification() {
        #expect(VoiceIntentClassifier.systemPrompt.contains("You are not the"))
        #expect(VoiceIntentClassifier.systemPrompt.contains("never ask for clarification"))
    }

    @Test func cacheKeysFoldCaseAndPunctuation() {
        #expect(
            VoiceIntentClassifier.cacheKey(for: "Clean up my Downloads folder!")
                == VoiceIntentClassifier.cacheKey(for: "clean up my downloads folder")
        )
    }
}
